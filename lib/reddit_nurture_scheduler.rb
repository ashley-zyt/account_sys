# Reddit 养号调度器 —— 每天定时轮询浏览器，异步逐个下发养号/状态检测。
#
# 定位：Reddit 是独立轻量模块，不做独立账号表、不手动录入。每个浏览器（非云手机、已绑机器域名）
#       即一个 Reddit 账号；轮询时自动 find_or_create 一条 RedditNurtureState（1:1）。
#
# 轮转：按 last_nurture_at 升序（最久没养号优先）取前 N 个，每天定时执行几个、慢慢从先到后。
# 异步：async: true 下发，机器端立即返回 accepted + task_id，登记 BrowserTaskRecord 供后台查进度；
#       完成后回调 /api/v1/browser_tasks/result，由 BrowserTaskResultHandler.handle_reddit_nurture 回写状态。
class RedditNurtureScheduler
  # 参与定时养号的机器（机器A / 机器B）
  MACHINES = %w[agclienta.juzhiic.com agclientb.juzhiic.com].freeze
  # 每台机器每轮最多下发几个账号
  PER_MACHINE = 6
  # 异步下发立即返回，超时不必给足（区别于同步养号要等执行完）
  DISPATCH_TIMEOUT_SECONDS = 60

  # info 关键词 → 状态分类（顺序敏感，特定错误在前，正常在后，兜底 unknown）
  CLASSIFY_RULES = [
    [/人机验证|Prove your humanity/, 'human_verify'],
    [/网络封禁|blocked by network security/, 'network_banned'],
    [/未登录/, 'not_logged_in'],
    [/导航失败/, 'nav_failed'],
    [/状态正常/, 'normal']
  ].freeze

  class << self
    # 统一入口（由 schedule.rb 每小时 05 分定时调用）：逐台机器下发
    def run
      MACHINES.each do |machine_host|
        begin
          run_for_machine(machine_host)
        rescue => e
          Rails.logger.error "[RedditNurture] 机器 #{machine_host} 调度异常: #{e.class} #{e.message}"
        end
      end
    end

    # 单台机器：先确认无执行中任务，再下发 PER_MACHINE 个状态正常的账号（最久未养号优先）
    def run_for_machine(machine_host)
      # 1. 该机器已有执行中的养号任务（nurturing=true）→ 跳过本轮
      if RedditNurtureState.joins(browser: :machine)
                           .where(machines: { host: machine_host }, nurturing: true)
                           .exists?
        Rails.logger.info "[RedditNurture] 机器 #{machine_host} 有执行中的养号任务，本轮跳过"
        return
      end

      # 2. 该机器上「状态正常」且未进行中的账号，最久未养号优先取 PER_MACHINE 个
      states = RedditNurtureState.joins(browser: :machine)
                                 .where(machines: { host: machine_host })
                                 .where(status: 'normal', nurturing: false)
                                 .order(Arel.sql("last_nurture_at IS NULL DESC, last_nurture_at ASC"))
                                 .limit(PER_MACHINE)
                                 .to_a

      if states.empty?
        Rails.logger.info "[RedditNurture] 机器 #{machine_host} 无「状态正常」的可用账号"
        return
      end

      dispatched = 0
      states.each { |s| dispatched += 1 if dispatch(s) }

      Rails.logger.info "[RedditNurture] 机器 #{machine_host} 本轮下发 #{dispatched}/#{states.size} 个养号任务"
    end

    # 异步下发单个浏览器的 Reddit 养号/状态检测。
    # @return [Boolean] 是否成功下发（机器端 accepted）
    def dispatch(state)
      browser = state.browser
      return false if browser.nil?

      machine_host = browser.machine_host
      if machine_host.blank?
        Rails.logger.warn "[RedditNurture] #{state.profile_name} 未设置机器域名，跳过"
        return false
      end

      endpoint = "https://#{machine_host}/accounts/nurture"
      payload  = {
        profile_name: browser.profile_name,
        platform: 'reddit',
        async: true,
        ref: "RedditNurtureState:#{state.id}"
      }

      response = RemoteApiClient.post(endpoint, payload, read_timeout: DISPATCH_TIMEOUT_SECONDS)
      body     = JSON.parse(response.body)

      unless body['type'] == 'accepted'
        Rails.logger.warn "[RedditNurture] #{state.profile_name} 未按异步受理: #{body.inspect}"
        return false
      end

      # 标记进行中，防止重复下发；登记机器端任务，供后台查进度 + 超时兜底
      state.update!(nurturing: true)
      BrowserTaskRecord.track!(
        machine_task_id: body['task_id'],
        ref: "RedditNurtureState:#{state.id}",
        task_type: 'nurture',
        profile_name: browser.profile_name,
        machine_ip: machine_host
      )

      Rails.logger.info "[RedditNurture] #{state.profile_name} 已异步下发（task_id=#{body['task_id']}）"
      true
    rescue => e
      Rails.logger.error "[RedditNurture] #{state.profile_name} 下发异常: #{e.class} #{e.message}"
      false
    end

    # info 分类
    def classify(info)
      CLASSIFY_RULES.each do |pattern, result|
        return result if info.to_s.match?(pattern)
      end
      'unknown'
    end
  end
end
