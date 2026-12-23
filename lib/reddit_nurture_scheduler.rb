# Reddit 养号调度器 —— 每天定时轮询浏览器，异步逐个下发养号/状态检测。
#
# 定位：Reddit 是独立轻量模块，不做独立账号表、不手动录入。每个浏览器（非云手机、已绑机器域名）
#       即一个 Reddit 账号；轮询时自动 find_or_create 一条 RedditNurtureState（1:1）。
#
# 轮转：按 last_nurture_at 升序（最久没养号优先）取前 N 个，每天定时执行几个、慢慢从先到后。
# 异步：async: true 下发，机器端立即返回 accepted + task_id，登记 BrowserTaskRecord 供后台查进度；
#       完成后回调 /api/v1/browser_tasks/result，由 BrowserTaskResultHandler.handle_reddit_nurture 回写状态。
class RedditNurtureScheduler
  # 每轮最多下发几个账号
  NURTURE_PER_RUN = 5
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
    # 统一入口（由 schedule.rb 每天定时调用）
    def run
      browsers = Browser.joins(:machine)
                        .where.not("browsers.profile_name LIKE ?", "%云手机%")
                        .where.not(machines: { host: [nil, ""] })
                        .to_a

      if browsers.empty?
        Rails.logger.info "[RedditNurture] 没有可养号的浏览器，跳过"
        return
      end

      # 1:1 建立状态（首次轮询自动建），只保留「状态正常」的账号（状态正常即启用养号）
      states = browsers.map do |b|
        s = RedditNurtureState.find_or_create_by!(browser_id: b.id) do |st|
          st.profile_name = b.profile_name
        end
        s.status == 'normal' ? s : nil
      end.compact

      # 排除「进行中」的，最久未养号优先，取前 N 个
      targets = states.select { |s| !s.nurturing }
                      .sort_by { |s| s.last_nurture_at || Time.at(0) }
                      .first(NURTURE_PER_RUN)

      dispatched = 0
      targets.each do |state|
        dispatched += 1 if dispatch(state)
      end

      Rails.logger.info "[RedditNurture] 本轮下发完成（#{dispatched}/#{targets.size} 个）"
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
