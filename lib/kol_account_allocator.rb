# KOL 内部发信账号调度器
#
# 分配策略：
#   1. 账号状态=正常 且 平台一致
#   2. 必须有发文记录（一条发文都没有则略过），平均浏览量只作优先级排序、不再作为门槛
#   3. 按平均浏览量从高到低选择
#   4. 单个账号每日最多尝试发私信 5 次（成功+失败都算），发满当天不再分配、次日继续
#   5. 风控/发送失败的账号休眠一段时间，期间不参与分配
#   6. Twitter 平台例外：固定用 TWITTER_PINNED_ACCOUNT_ID 一个账号发，其余 twitter 账号不参与；
#      该账号状态异常/休眠时直接停发（不回退其它账号）
class KolAccountAllocator
  MAX_CONTACTS_PER_DAY = 5  # 默认值，可被 config/kol_scheduler.yml 的 max_contacts_per_day 覆盖
  # 「对方拒绝私信」失败消息的 error_msg 前缀。这类失败是对方问题、非我方账号问题，
  # 不计入每日发信额度（额度应只统计「真正有效的发送尝试」）。
  DM_REFUSED_ERROR_PREFIX = '对方拒绝私信：'.freeze
  # 同一账号两次发送私信的最小间隔，避免同一账号短时间高频发送
  PER_ACCOUNT_INTERVAL = 5.minutes
  CONFIG_PATH = Rails.root.join('config/kol_scheduler.yml')
  # 当前只接通 twitter 私信（其它平台暂不联系）
  SUPPORTED_PLATFORMS = %w[twitter].freeze
  # 无发文数据、无需按浏览量评分的平台（直接返回全部正常账号）
  SKIP_POST_SCORING_PLATFORMS = %w[facebook].freeze
  # Twitter 平台专属发信账号：所有 twitter 联系方式固定用该账号发；
  # 该账号状态非「正常」（封禁/未登录/停用等）时直接停发，不回退其它账号。
  TWITTER_PINNED_ACCOUNT_ID = 934

  class << self
    # 读取调度配置（config/kol_scheduler.yml），文件不存在或字段缺失回退默认值
    def settings
      @settings ||= begin
        require 'yaml'
        File.exist?(CONFIG_PATH) ? (YAML.load_file(CONFIG_PATH) || {}) : {}
      end
    end

    # 单账号每日尝试发私信的上限（可后台配置，成功+失败都算）。
    # 配置为 0 或负数表示不限制（测试浏览器账号时用）。
    def max_contacts_per_day
      v = (settings['max_contacts_per_day'].presence || MAX_CONTACTS_PER_DAY).to_i
      v <= 0 ? 1_000_000_000 : v
    end

    # 清除配置缓存（后台修改 yml 后调用，使新值立即生效）
    def reload_settings!
      @settings = nil
    end

    def supported_platform?(platform)
      SUPPORTED_PLATFORMS.include?(platform.to_s)
    end

    # 分配一个可用账号；无可用账号或平台未接通时返回 nil
    # @param channel [Symbol, String] 触达方式：:x_api（X 认证，默认）/ :browser（指纹浏览器）。
    #   x_api 时只选「X 授权成功」的账号（有可用 access_token）。
    # @param domain_id [Integer, nil] 目标领域 ID。传入时**只选领域相同的账号**（不同领域的直接跳过）。
    def allocate(platform, exclude_ids: [], channel: :x_api, domain_id: nil)
      return nil unless supported_platform?(platform)

      # Twitter 固定用专属账号（TWITTER_PINNED_ACCOUNT_ID）发：
      # 账号不存在/风控休眠中 → 直接返回 nil 停发，绝不回退其它账号。
      # 不校验 status（934 保持「浏览养护」等原状态仍可发私信），只认这个 ID。
      if platform.to_s == 'twitter'
        if channel.to_s == 'x_api'
          # API 通道：固定 934（不分领域），需 X 授权
          pinned = Account.find_by(id: TWITTER_PINNED_ACCOUNT_ID)
          return nil if pinned.nil?
          return nil if pinned.kol_sleeping?
          return nil if exclude_ids.include?(pinned.id)
          return nil unless pinned.x_credential&.authorized?
          return nil if today_contact_count(pinned) >= max_contacts_per_day
          return nil if account_recently_sent?(pinned)
          return pinned
        else
          # 浏览器通道：同领域其他 twitter 账号（绑定浏览器、非云手机、非 934）。
          # 浏览器发私信不依赖发文数据，改用 browser_candidates（不评分），
          # 避免新补充、尚未抓取发文的账号被 ordered_candidates 的「无发文即略过」排除。
          candidates = browser_candidates('twitter').reject { |a| a.id == TWITTER_PINNED_ACCOUNT_ID }
          candidates = filter_by_domain(candidates, domain_id) if domain_id.present?
          candidates.each do |account|
            next if exclude_ids.include?(account.id)
            next if account.kol_sleeping?
            next if today_contact_count(account) >= max_contacts_per_day
            next if account_recently_sent?(account)
            next if account.browser&.machine_host.blank? || account.browser&.cloud_phone?
            return account
          end
          nil
        end
      end

      candidates = ordered_candidates(platform)

      # 领域硬过滤：账号 theme 所属领域（Theme.domain_id）必须 == 目标领域，不同领域的账号直接排除
      candidates = filter_by_domain(candidates, domain_id) if domain_id.present?

      candidates.each do |account|
        next if exclude_ids.include?(account.id)
        next if account.kol_sleeping?
        next if today_contact_count(account) >= max_contacts_per_day
        # 同一账号 5 分钟内已发过私信：跳过，避免高频
        next if account_recently_sent?(account)
        # X 认证方式：只选 X 授权成功的账号
        next if channel.to_s == 'x_api' && !account.x_credential&.authorized?
        # 指纹浏览器方式：只选绑定了浏览器（有 machine_ip）的账号；云手机不下发浏览器私信
        next if channel.to_s != 'x_api' && (account.browser&.machine_host.blank? || account.browser&.cloud_phone?)
        return account
      end
      nil
    end

    # 判断账号是否走 X API 通道：934（API 专属账号）走 API，其余走浏览器。
    # 双通道改造后，发送/查回复/回复的通道一律按「账号」判断，不再按平台写死 twitter=API。
    def x_api_account?(account)
      account.present? && account.id == TWITTER_PINNED_ACCOUNT_ID
    end

    # 查回复通道判定（与发送通道解耦）：仅浏览器。
    # X 的私信已升级为端到端加密（X Chat），旧接口 dm_events 只能读明文会话，加密会话整段返回空
    # （不报错，看起来像分页 bug），导致对方回复查不到。浏览器读的是真实 X 页面，能看到加密消息，
    # 因此查回复只用浏览器（账号需绑定可用浏览器：有 machine_host、非云手机）；无浏览器则跳过，不再退回 X API。
    def reply_check_via_browser?(account)
      account.present? &&
        account.browser.present? &&
        account.browser.machine_host.present? &&
        !account.browser.cloud_phone?
    end

    # 分配联系账号：twitter 走「934 API 优先 + 同领域浏览器补充」；其它平台走浏览器。
    # 供自动触达 / 人工联系 / 人工回复共用（人工回复优先用历史账号时会先自行取 current_account，再落到这里兜底）。
    def allocate_for_contact(contact, exclude_ids: [])
      if contact.platform.to_s == 'twitter'
        allocate(contact.platform, exclude_ids: exclude_ids, channel: :x_api, domain_id: contact.kol&.domain_id) ||
          allocate(contact.platform, exclude_ids: exclude_ids, channel: :browser, domain_id: contact.kol&.domain_id)
      else
        allocate(contact.platform, exclude_ids: exclude_ids, channel: :browser, domain_id: contact.kol&.domain_id)
      end
    end

    # 发送失败/风控后永久休眠内部账号（不再自动恢复，需人工在「限制管理」页解除休眠）
    def sleep_account(account)
      account.update!(kol_sleep_until: 100.years.from_now)
    end

    # 判断是否「今日配额已耗尽」：所有支持平台的正常账号，今日尝试次数（排队中+成功+失败）都达到上限（或平台无账号）。
    # 配额耗尽时应等第二天自然日重置，而不是短时间重试空转。
    def quota_exhausted?
      SUPPORTED_PLATFORMS.all? do |platform|
        # Twitter 双通道：934 API + 所有正常 twitter 账号（浏览器）都要算配额，两者独立并行累计
        if platform.to_s == 'twitter'
          pinned = Account.find_by(id: TWITTER_PINNED_ACCOUNT_ID)
          account_ids = Account.active.where(platform: 'twitter').pluck(:id)
          account_ids << pinned.id if pinned.present?
          account_ids.uniq!
        else
          account_ids = Account.active.where(platform: platform).pluck(:id)
        end
        next true if account_ids.empty?

        sent = KolMessage.where(
          account_id: account_ids,
          direction: KolMessage.directions[:outgoing],
          status: [
            KolMessage.statuses[:queued],
            KolMessage.statuses[:sent_success],
            KolMessage.statuses[:sent_failed]
          ],
          created_at: Time.current.beginning_of_day..Time.current.end_of_day
        ).where.not(
          "status = ? AND error_msg LIKE ?",
          KolMessage.statuses[:sent_failed],
          "#{DM_REFUSED_ERROR_PREFIX}%"
        ).group(:account_id).count

        account_ids.all? { |id| sent[id].to_i >= max_contacts_per_day }
      end
    end

    private

    # 领域过滤：账号 theme 所属领域（Theme.domain_id）必须 == 目标领域，不同领域的账号直接排除
    def filter_by_domain(candidates, domain_id)
      theme_domains = Theme.where(name: candidates.map(&:theme).compact.uniq).pluck(:name, :domain_id).to_h
      candidates.select { |a| theme_domains[a.theme] == domain_id }
    end

    # 浏览器发私信候选：正常账号按「最久未使用」优先。
    # 与 ordered_candidates 的区别：不依赖发文数据评分，新账号（无发文记录）也能参与分配。
    def browser_candidates(platform)
      Account.active.where(platform: platform).includes(:browser).order(:last_used_at, :id).to_a
    end

    # 正常 + 同平台，按「近七条发文」的平均浏览量降序；
    # 一条发文都没有的账号直接略过（不参与分配）。
    def ordered_candidates(platform)
      account_ids = Account.active.where(platform: platform).pluck(:id)
      return [] if account_ids.empty?

      # 无发文数据的平台（如 facebook）跳过浏览量评分，直接返回全部正常账号，
      # 按「最久未使用」优先，兼顾账号轮询平衡
      if SKIP_POST_SCORING_PLATFORMS.include?(platform.to_s)
        return Account.where(id: account_ids).includes(:x_credential, :browser).order(:last_used_at, :id).to_a
      end

      # 按发文日期倒序拉取每个账号的浏览量，再逐个账号截取最近 7 条
      stats = PostStat.where(account_id: account_ids)
                      .order(account_id: :asc, post_date: :desc, id: :desc)
                      .pluck(:account_id, :views_count)

      by_account = Hash.new { |h, k| h[k] = [] }
      stats.each do |account_id, views_count|
        list = by_account[account_id]
        list << views_count.to_i if list.size < 7
      end

      scored = []
      by_account.each do |account_id, views|
        next if views.empty?          # 一条发文都没有：略过
        scored << [account_id, views.sum.to_f / views.size]
      end

      # 只按平均浏览量降序排序（作为优先级），不再以浏览量作为分配门槛
      scored.sort_by! { |_id, avg| -avg }
      ids = scored.map(&:first)
      accounts_by_id = Account.where(id: ids).includes(:x_credential, :browser).index_by(&:id)
      ids.map { |id| accounts_by_id[id] }.compact
    end

    # 单个账号今日「尝试发私信」的次数：排队中 + 成功 + 失败都算一次。
    # queued（已下发异步、等机器端回调）也必须算，否则 async 通道回调前配额失效，
    # 高浏览量账号会被连续选中无限下发（曾出现连续 9 条同一账号）。
    # 「对方拒绝私信」（dm_refused）不计入：那是对方不接受私信，非我方账号的发送尝试，
    # 不应消耗每日额度。
    def today_contact_count(account)
      KolMessage.where(
        account_id: account.id,
        direction: KolMessage.directions[:outgoing],
        status: [
          KolMessage.statuses[:queued],
          KolMessage.statuses[:sent_success],
          KolMessage.statuses[:sent_failed]
        ]
      ).where.not(
        "status = ? AND error_msg LIKE ?",
        KolMessage.statuses[:sent_failed],
        "#{DM_REFUSED_ERROR_PREFIX}%"
      ).where(created_at: Time.current.beginning_of_day..Time.current.end_of_day).count
    end

    # 该账号最近一次发送私信是否距今不足频控间隔（默认 5 分钟，可用 per_account_interval_minutes 覆盖）。
    # 配置为 0 或负数表示不频控（测试浏览器账号时用）。
    def account_recently_sent?(account)
      interval_minutes = (settings['per_account_interval_minutes'].presence || (PER_ACCOUNT_INTERVAL / 60)).to_i
      return false if interval_minutes <= 0
      last = KolMessage.where(account_id: account.id, direction: :outgoing).maximum(:occurred_at)
      last && Time.current - last < interval_minutes.minutes
    end
  end
end
