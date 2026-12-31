# KOL 自动化触达调度器
#
# 职责：
#   1. 扫描 Pending 状态的 KOL，按渠道优先级启动首次触达
#   2. 等待期到期的 Contacting KOL，切换至下一优先级渠道继续触达
#   3. 提供人工干预入口：立即联系（manual_contact）与人工打字发送（manual_send）
#   4. 模板匹配 + 变量校验：自动触达缺变量时跳过并标记；人工触达缺变量时阻断
class KolScheduler
  # 发出消息后等待对方回复的固定时长（工作日，自动跳过周六周日）
  REPLY_WAIT_DAYS = 2
  # 单个联系方式回复监测总时长（自然日，从最后一次发送成功起算）
  REPLY_MONITOR_DAYS = 30
  # 所有平台都发送失败后的重试间隔（小时）
  RETRY_HOURS = 1
  # 同一平台（联系方式）最多尝试的账号数（默认值，可被 config/kol_scheduler.yml 覆盖）
  MAX_ACCOUNTS_PER_PLATFORM = 2
  # 每轮 run 最多下发到机器端（浏览器通道）的私信条数，避免机器端异步任务堆积
  MAX_BROWSER_DISPATCH_PER_RUN = 20
  # 私信下发后超过此时长仍未收到结果反馈，判定为「发送超时」并标记 sent_timeout
  SEND_TIMEOUT_HOURS = 1
  # 全局私信发送间隔：任意两次发送私信至少间隔 5 分钟（5 分钟只发一次，避免高频）
  SEND_INTERVAL = 5.minutes

  CONFIG_PATH = Rails.root.join('config/kol_scheduler.yml')

  class << self
    # 读取调度配置（config/kol_scheduler.yml），文件不存在或字段缺失时回退到常量默认值
    def settings
      @settings ||= begin
        require 'yaml'
        File.exist?(CONFIG_PATH) ? (YAML.load_file(CONFIG_PATH) || {}) : {}
      end
    end

    # 读取整型配置项，缺失时回退到默认值
    def config_int(key, default)
      val = settings[key.to_s]
      val.present? ? val.to_i : default
    end

    def max_accounts_per_platform
      config_int(:max_accounts_per_platform, MAX_ACCOUNTS_PER_PLATFORM)
    end

    def reply_wait_days
      config_int(:reply_wait_days, REPLY_WAIT_DAYS)
    end

    def reply_monitor_days
      config_int(:reply_monitor_days, REPLY_MONITOR_DAYS)
    end

    def retry_hours
      config_int(:retry_hours, RETRY_HOURS)
    end

    def run
      setup_logger("kol_scheduler.log")
      Rails.logger.info "[KolScheduler] 开始自动化触达扫描"
      @browser_dispatch_count = 0  # 重置本轮浏览器通道下发计数
      process_pending
      process_due_contacting
      process_contact_expiry
      Rails.logger.info "[KolScheduler] 自动化触达扫描完成（本轮浏览器通道下发 #{@browser_dispatch_count.to_i} 条）"
    end

    # 私信发送超时兜底：把「下发后超过 SEND_TIMEOUT_HOURS 小时仍未收到结果反馈」的待发送私信
    # 标记为 sent_timeout（区别于明确失败的 sent_failed），并同步登记记录为「已丢失/结果未知」。
    # 同时把仍卡在「联系中」的 KOL/联系方式回退待联系，避免回调丢失后永久卡死。
    def process_send_timeouts
      cutoff = SEND_TIMEOUT_HOURS.hours.ago

      stale = KolMessage.where(status: :queued)
                        .where("created_at <= ?", cutoff)

      count = 0
      stale.find_each do |message|
        message.update!(status: :sent_timeout, error_msg: "下发后超过 #{SEND_TIMEOUT_HOURS} 小时未反馈")
        BrowserTaskRecord.where(ref: "kol_message:#{message.id}", status: BrowserTaskRecord::STATUS_PENDING)
                         .update_all(status: BrowserTaskRecord::STATUS_UNKNOWN,
                                     message: "发送超时（超过 #{SEND_TIMEOUT_HOURS} 小时未反馈）")

        # 回调丢失导致的状态卡死：仅当联系方式仍是「联系中」（未被后续消息处理）才回退，
        # 避免误伤已成功/已回复的联系方式。
        contact = message.kol_contact
        kol = message.kol
        if contact&.contacting?
          contact.update!(status: :active, monitor_until: nil, next_poll_at: nil)
          kol.update!(status: :pending, next_action_at: nil) if kol && %w[contacting].include?(kol.status.to_s)
        end
        count += 1
      end

      Rails.logger.info "[KolScheduler] 私信发送超时兜底：标记 #{count} 条为 sent_timeout"
      count
    end

    def process_pending
      Kol.pending_queue.find_each do |kol|
        break if browser_dispatch_limit_reached?
        safely(kol) { run_outreach(kol, scenario: :first_contact) }
      end
    end

    def process_due_contacting
      Kol.where(status: :contacting)
         .where("next_action_at IS NULL OR next_action_at <= ?", Time.current)
         .find_each do |kol|
        break if browser_dispatch_limit_reached?
        safely(kol) { advance(kol) }
      end
    end

    # 本轮浏览器通道（机器端异步）下发是否已达上限
    def browser_dispatch_limit_reached?
      @browser_dispatch_count.to_i >= MAX_BROWSER_DISPATCH_PER_RUN
    end

    # 向「尚未联系」的有效渠道发送（按优先级），返回是否有发送成功
    # 仅启用平台（X / Instagram）的联系方式参与自动触达
    def run_outreach(kol, scenario:)
      contacts = kol.kol_contacts
        .where(status: KolContact.statuses[:active])
        .where(messaging_enabled: true)
        .where(platform: KolContact::ENABLED_PLATFORMS)
        .order(priority: :asc, id: :asc)
        .to_a
        .select { |c| KolAccountAllocator.supported_platform?(c.platform) }

      if contacts.empty?
        # 没有任何可私信的联系方式（对方关 DM / 平台未开发私信 / 已停用）：判定无法联系，终止不再重试
        kol.update!(status: :unreachable, next_action_at: nil)
        return false
      end

      contacts.each do |contact|
        outcome = send_on_contact(kol, contact, scenario: scenario)
        return true if outcome == :success
        return false if outcome == :suspended  # 缺变量等 KOL 级问题，停止本次
        if outcome == :rate_limited
          # 全局限流：5 分钟内已发过私信，稍后再试
          kol.update!(next_action_at: SEND_INTERVAL.from_now)
          return false
        end
        # :exhausted → 换下一个平台的联系方式继续
      end

      # 所有平台都未发送成功
      if kol.has_outreachable_contacts?
        # 仍有可触达渠道（账号异常/限流等），稍后重试
        if KolAccountAllocator.quota_exhausted?
          # 账号今日配额已用完：直接停下，等第二天自然日配额重置再继续
          kol.update!(next_action_at: Time.current.tomorrow.beginning_of_day)
        else
          # 发送失败（账号异常/网络等）：短时间后重试
          kol.update!(next_action_at: retry_hours.hours.from_now)
        end
      else
        # 已无可触达渠道（如对方拒绝私信后渠道被停用）：置无法联系，不再重试
        kol.update!(status: :unreachable, next_action_at: nil)
      end
      false
    end

    # 2 个工作日无回复后切换：尝试下一个「未联系」渠道；当前渠道保持 monitoring，交给监测到期处理
    def advance(kol)
      if kol.has_outreachable_contacts?
        run_outreach(kol, scenario: :follow_up)
      else
        # 没有可私信渠道时，交给完整状态重算：有 contacting 则保持等回复，有 replied 转待回复，
        # 都没有才归位为未回复/无法联系。避免把「仍在等回复」的 KOL 误判为无法联系。
        reevaluate_kol_status(kol)
      end
    end

    # 处理 30 天监测窗口到期的联系方式：标记为「无回应」，并重新评估 KOL 状态
    def process_contact_expiry
      expired = KolContact.where(status: KolContact.statuses[:contacting])
                          .where("monitor_until IS NOT NULL AND monitor_until <= ?", Time.current)
      return if expired.none?

      kol_ids = expired.distinct.pluck(:kol_id)
      expired.update_all(status: KolContact.statuses[:unresponsive])
      Rails.logger.info "[KolScheduler] #{kol_ids.size} 个 KOL 的联系方式监测到期"

      Kol.where(id: kol_ids).find_each do |kol|
        safely(kol) { reevaluate_kol_status(kol) }
      end
    end

    # 依据联系方式的独立状态，重算 KOL 的自动化状态（仅针对 pending / contacting / in_conversation）
    def reevaluate_kol_status(kol)
      return unless %w[pending contacting in_conversation].include?(kol.status.to_s)

      # 跟进中：只盯当前渠道，不切换其他联系方式
      if kol.in_conversation?
        if kol.kol_contacts.where(status: KolContact.statuses[:replied]).exists?
          kol.update!(status: :replied_unprocessed, next_action_at: nil)
        elsif kol.kol_contacts.where(status: KolContact.statuses[:contacting]).exists?
          # 仍监测中，保持跟进中
        else
          # 监测到期且无新回复 → 未回复
          kol.update!(status: :unresponsive, next_action_at: nil)
        end
        return
      end

      if kol.kol_contacts.where(status: KolContact.statuses[:replied]).exists?
        kol.update!(status: :replied_unprocessed, next_action_at: nil)
      elsif kol.kol_contacts.where(status: KolContact.statuses[:contacting]).exists?
        kol.update!(status: :contacting)
      elsif kol.kol_contacts.where(status: KolContact.statuses[:active]).exists?
        # 有 active 联系方式：可私信 → 重新待联系；都不可私信 → 无法联系
        if kol.has_outreachable_contacts?
          kol.update!(status: :pending, next_action_at: nil)
        else
          kol.update!(status: :unreachable, next_action_at: nil)
        end
      else
        # 没有 active/contacting/replied（都监测到期未回复）→ 未回复
        kol.update!(status: :unresponsive, next_action_at: nil)
      end
    end

    # ---- 人工干预 ----

    # 立即联系：最高优先级，绕过排队，可强制指定渠道/账号
    def manual_contact(kol, contact: nil, account: nil, content: nil)
      contact ||= kol.active_contacts.first
      return { ok: false, error: "该 KOL 没有可用联系渠道" } if contact.nil?

      # 立即联系：外部指定账号则用它；否则 twitter 走「934 API 优先 + 同领域浏览器补充」，其它平台走浏览器
      account ||= KolAccountAllocator.allocate_for_contact(contact)
      return { ok: false, error: "该平台暂无可用的内部账号（可能已达每日上限或处于风控休眠）" } if account.nil?

      # 未提供自定义内容时，走模板 + 变量校验
      if content.blank?
        template = find_template(kol, contact, :first_contact)
        missing = template ? kol.missing_variables(template.required_variable_keys) : []
        return { ok: false, error: "缺少模板变量：#{missing.join('、')}" } if missing.any?
      end

      result = deliver_message(kol, contact, account, content: content.presence, source: :manual, scenario: :first_contact)

      case result
      when :success
        deadline = kol.latest_outgoing_message&.wait_until || next_wait_time
        kol.update!(
          status: :contacting,
          current_contact_id: contact.id,
          current_account_id: account.id,
          last_contacted_at: Time.current,
          next_action_at: deadline
        )
        { ok: true }
      when :async_accepted
        { ok: true, async: true, message: "已受理，发送结果稍后更新" }
      when :account_risk
        { ok: false, error: "内部账号异常（已自动休眠），请更换账号后重试" }
      when :rate_limited
        { ok: false, error: "私信发送间隔需 5 分钟，请稍后再试" }
      else
        { ok: false, error: "发送失败，请稍后重试" }
      end
    end

    # 人工打字发送（跟进/回复）
    def manual_send(kol, contact: nil, account: nil, content:)
      contact ||= kol.current_contact || kol.active_contacts.first
      return { ok: false, error: "缺少联系渠道" } if contact.nil?

      # 回复对方优先用「上次联系账号」（current_account）保持对话一致；
      # 没有则按 twitter「934 API 优先 + 同领域浏览器补充」、其它平台浏览器分配
      account ||= kol.current_account || KolAccountAllocator.allocate_for_contact(contact)
      return { ok: false, error: "缺少内部账号（可能已达上限或处于风控休眠）" } if account.nil?

      result = deliver_message(kol, contact, account, content: content, source: :manual, scenario: nil)

      case result
      when :success
        if kol.replied_unprocessed? || kol.in_conversation?
          # 对方问问题/持续对话：人工回复后继续监测当前渠道（不切换其他联系方式）
          contact.update!(
            status: :contacting,
            monitor_until: reply_monitor_days.days.from_now,
            last_sent_at: Time.current,
            next_poll_at: 12.hours.from_now,
            last_used_at: Time.current
          )
          kol.update!(status: :in_conversation, next_action_at: nil)
        elsif %w[pending reserved].include?(kol.status.to_s)
          # 人工已成功发消息：从「待联系/未开始」转为「联系中」，避免自动化再次触达
          deadline = kol.latest_outgoing_message&.wait_until || next_wait_time
          kol.update!(
            status: :contacting,
            current_contact_id: contact.id,
            current_account_id: account.id,
            last_contacted_at: Time.current,
            next_action_at: deadline
          )
        end
        { ok: true }
      when :async_accepted
        { ok: true, async: true, message: "已受理，发送结果稍后更新" }
      when :account_risk
        { ok: false, error: "内部账号异常（已自动休眠），请更换账号后重试" }
      when :rate_limited
        { ok: false, error: "私信发送间隔需 5 分钟，请稍后再试" }
      else
        { ok: false, error: "发送失败，请稍后重试" }
      end
    end

    private

    # 在单个渠道上发送：同平台最多尝试 max_accounts_per_platform（可配置）个账号，
    # 都失败（账号异常 / API 调用错误）则返回 :exhausted，由调用方切换下一个平台
    # 返回 :success / :suspended / :exhausted
    def send_on_contact(kol, contact, scenario:)
      # twitter 走双通道：934 API 优先 + 同领域浏览器补充；其它平台只走浏览器
      if contact.platform.to_s == 'twitter'
        return send_twitter_dual_channel(kol, contact, scenario)
      end
      send_browser_loop(kol, contact, scenario, channel: :browser)
    end

    # twitter 双通道：先 934 API，失败/不可用再回退同领域浏览器账号
    def send_twitter_dual_channel(kol, contact, scenario)
      api_account = KolAccountAllocator.allocate(contact.platform, channel: :x_api, domain_id: contact.kol&.domain_id)
      if api_account
        result = deliver_message(kol, contact, api_account, source: :auto, scenario: scenario)
        case result
        when :success, :async_accepted then return :success
        when :missing_variables then return :suspended
        when :rate_limited then return :rate_limited
        when :target_invalid then return :exhausted
        # account_risk / other → 换浏览器通道继续
        end
      end
      send_browser_loop(kol, contact, scenario, channel: :browser)
    end

    # 单通道（浏览器）多账号重试：同平台最多尝试 max_accounts_per_platform 个账号，
    # 都失败返回 :exhausted，由调用方切换下一个平台
    def send_browser_loop(kol, contact, scenario, channel:)
      attempted = []
      loop do
        account = KolAccountAllocator.allocate(contact.platform, exclude_ids: attempted, channel: channel, domain_id: contact.kol&.domain_id)
        return :exhausted if account.nil?  # 该平台无更多可用账号（都已尝试/达上限/休眠）
        attempted << account.id

        result = deliver_message(kol, contact, account, source: :auto, scenario: scenario)

        case result
        when :success, :async_accepted then return :success
        when :missing_variables then return :suspended
        when :rate_limited then return :rate_limited  # 全局限流，本轮不再发
        when :target_invalid then return :exhausted  # 对方 user_id 无效，换账号无意义，停止该联系方式
        else
          # account_risk / other：换下一个账号；同平台换满 max_accounts_per_platform 个仍失败则换平台
          return :exhausted if attempted.size >= max_accounts_per_platform
        end
      end
    end

    # 发送单条消息并落库，返回 :success / :missing_variables / :account_risk / :target_invalid / :other
    def deliver_message(kol, contact, account, content: nil, source: :auto, scenario: nil)
      scenario ||= :first_contact

      # 模板匹配 + 变量校验（仅在未提供自定义内容时）
      template = nil
      if content.blank?
        template = find_template(kol, contact, scenario)
        missing = template ? kol.missing_variables(template.required_variable_keys) : []
        if missing.any?
          if source.to_s == "auto"
            kol.update!(variables_incomplete: true)
            Rails.logger.warn "[KolScheduler] KOL##{kol.id} 缺少变量 #{missing.join('、')}，标记待补全并跳过"
          end
          return :missing_variables
        end
        content = template ? template.render_for(kol) : fallback_content(kol)
      end

      # 全局节流：X API 通道 5 分钟内已发送过私信则本轮跳过（不落库、不发送）
      if KolAccountAllocator.x_api_account?(account) && global_send_rate_limited?
        Rails.logger.info "[KolScheduler] X 私信全局限流（5 分钟内已发送），跳过 KOL##{kol.id}"
        return :rate_limited
      end

      message = KolMessage.create!(
        kol: kol,
        kol_contact: contact,
        account: account,
        platform: contact.platform,
        direction: :outgoing,
        source: source,
        message_template: template,
        content: content,
        status: :queued,
        occurred_at: Time.current
      )

      result = if KolAccountAllocator.x_api_account?(account)
        KolXOutreach.send_message(account: account, contact: contact, content: content, message_id: message.id)
      else
        KolOutreachApi.send_single_message(
          platform: contact.platform,
          account: account,
          contact: contact,
          content: content,
          message_id: message.id
        )
      end

      # 异步受理（仅机器端通道）：等 /api/v1/browser_tasks/result 回调后由 apply_send_result 更新状态
      if result[:async]
        @browser_dispatch_count = @browser_dispatch_count.to_i + 1
        # 受理成功即转「联系中」，避免回调到达前 KOL 仍 pending 被下一轮重复触达
        mark_contacting_on_async(kol, contact, account)
        return :async_accepted
      end

      if result[:success]
        KolOutreachApi.apply_send_result(message, success: true)
        :success
      elsif result[:reason] == "account_risk"
        KolOutreachApi.apply_send_result(message, success: false, error: result[:error], reason: "account_risk")
        :account_risk
      elsif result[:reason] == "dm_refused"
        # 对方拒绝/不接受私信：消息体现错误 + 停用该联系方式（换账号也无用）+ 按 X 错误码自动标记不可私信原因
        KolOutreachApi.apply_send_result(message, success: false, error: "#{KolAccountAllocator::DM_REFUSED_ERROR_PREFIX}#{result[:error]}", reason: "network")
        updates = { status: :disabled }
        updates[:dm_blocked_reason] = result[:blocked_reason] if result[:blocked_reason].present?
        contact.update!(updates)
        # 对方不接受私信：若该 KOL 已没有其它可私信渠道，直接判定「无法联系」，不再重试
        kol.update!(status: :unreachable, next_action_at: nil) unless kol.has_outreachable_contacts?
        :target_invalid
      elsif result[:reason] == "target_invalid"
        # 联系方式问题：对方 @username 无效/用户不存在（账号不存在）→ 停用该联系方式并标记原因
        KolOutreachApi.apply_send_result(message, success: false, error: result[:error], reason: "network")
        contact.update!(status: :disabled, dm_blocked_reason: :username_not_found)
        # 若该 KOL 已没有其它可私信渠道，直接判定「无法联系」，不再重试
        kol.update!(status: :unreachable, next_action_at: nil) unless kol.has_outreachable_contacts?
        :target_invalid
      else
        KolOutreachApi.apply_send_result(message, success: false, error: result[:error], reason: "network")
        :other
      end
    end

    # 全局私信节流：最近一条 outgoing 消息距今不足 5 分钟（5 分钟只发一次）
    def global_send_rate_limited?
      last = KolMessage.where(direction: :outgoing).maximum(:occurred_at)
      last && Time.current - last < SEND_INTERVAL
    end

    # 异步受理成功即把 KOL/联系方式转「联系中」，避免机器端回调到达前 KOL 仍 pending
    # 被下一轮 process_pending 重复触达（曾出现同一目标连续收到多个账号消息）。
    # 仅更新状态、不标记消息成功；message 保持 queued，等回调由 apply_send_result 定最终结果。
    def mark_contacting_on_async(kol, contact, account)
      deadline = KolOutreachApi.next_wait_time
      contact.update!(
        status: :contacting,
        monitor_until: KolScheduler.reply_monitor_days.days.from_now,
        last_used_at: Time.current,
        last_sent_at: Time.current,
        next_poll_at: 12.hours.from_now
      )
      kol.update!(
        status: :contacting,
        current_contact_id: contact.id,
        current_account_id: account.id,
        last_contacted_at: Time.current,
        next_action_at: deadline
      )
    end

    def find_template(kol, contact, scenario)
      MessageTemplate.match_for(
        scenario: scenario,
        platform: contact.platform,
        domain_id: kol.domain_id
      ).includes(:message_template_versions, :message_variables).order(:id).first
    end

    def fallback_content(kol)
      "Hi #{kol.name}, this is our team reaching out. Looking forward to connecting!"
    end

    def next_wait_time
      business_days_from_now(reply_wait_days)
    end

    # 返回 N 个工作日后的时间点，自动跳过周六周日
    def business_days_from_now(days)
      t = Time.current
      count = 0
      while count < days
        t += 1.day
        count += 1 if t.wday.between?(1, 5) # 周一~周五
      end
      t
    end

    def safely(kol)
      yield
    rescue => e
      Rails.logger.error "[KolScheduler] KOL##{kol&.id} 处理异常: #{e.message}"
      Rails.logger.error e.backtrace.join("\n")
    end

    def setup_logger(file)
      logger = ActiveSupport::Logger.new(File.join(Rails.root, "log", file))
      logger.formatter = Rails.logger.formatter
      Rails.logger = logger
    end
  end
end
