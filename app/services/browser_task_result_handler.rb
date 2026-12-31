# 机器端异步任务回调结果处理器 —— 按 ref 分派，更新对应任务/记录状态。
#
# 供两处复用：
#   1. Api::V1::BrowserTasksController（机器端正常回调）
#   2. 超时兜底（下发后长时间无回调，主动查机器端真实状态后补处理）
class BrowserTaskResultHandler
  # 处理一次任务结果（按 ref 分派）
  # @param ref [String] account_sys 透传标识，如 "MoveTask:123" / "WarmupTask:456" / "Account:789" / "kol_message:12" / "kol_contact:34"
  # @param status [String] "success" / "failed"
  # @param message [String] 动作统计或错误信息
  # @param result [Object, nil] 任务详细结果
  # @return [Hash] { type:, message: }
  #
  # 注意：ref 指向的不是本系统任务（如外部系统直接调用机器端后回传）时，不会报错，
  # 而是静默忽略并返回 success —— 这类任务本就不该由 account_sys 处理。
  def self.process(ref:, status:, message:, result: nil, screenshot_url: nil)
    # 回调路径的 result 是 ActionController::Parameters（并非 Hash），统一转成普通 Hash，
    # 否则下方 result.is_a?(Hash) / result['replies'] 会取不到值，导致回复/截图等结果丢失。
    result = result.to_unsafe_h if result.is_a?(ActionController::Parameters)

    # 提取机器端回传的截图 URL（兼容顶层参数 + result 内嵌两种）
    shot = extract_screenshot_url(result, screenshot_url)
    # 失败且带截图 → 落一条报错截图记录（所有任务类型通用）
    record_error_screenshot(ref, message, shot) if status != 'success' && shot.present?

    model_name, id = ref.to_s.split(':', 2)
    id = id.to_i

    case model_name
    when 'WarmupTask'      then handle_warmup(id, status, message)
    when 'RedditNurtureState' then handle_reddit_nurture(id, status, message)
    when 'Account'         then handle_fetch(ref, status, message, result)
    when 'kol_message'     then handle_kol_send(id, status, message)
    when 'kol_contact'     then handle_kol_reply(id, status, message, result)
    when 'comment_task'    then handle_comment(id, status, message)
    when 'PostformeAuth'   then handle_postforme_auth(id, status)
    when 'PostpeerAuth'    then handle_postpeer_auth(id, status)
    else                        handle_publish(model_name, id, status, message)
    end
  end

  # 提取截图 URL：优先顶层参数，其次 result（Hash）内的 screenshot_url
  def self.extract_screenshot_url(result, screenshot_url)
    shot = screenshot_url.presence
    if result.is_a?(Hash)
      shot ||= result['screenshot_url'].presence
      shot ||= result[:screenshot_url].presence
    end
    shot
  end

  # 由 ref 前缀推断 task_type（与 BrowserTaskRecord.task_type 对应）
  def self.task_type_from_ref(ref)
    case ref.to_s.split(':', 2).first
    when 'WarmupTask'   then 'nurture'
    when 'Account'      then 'fetch'
    when 'kol_message'  then 'send_message'
    when 'kol_contact'  then 'check_reply'
    when 'comment_task' then 'twitter_comment'
    else 'publish'
    end
  end

  # 尽量从 ref 反查 account_id / browser_id
  def self.resolve_ref_owner(ref)
    model_name, id_str = ref.to_s.split(':', 2)
    id = id_str.to_i
    case model_name
    when 'Account'
      [id, nil]
    when 'WarmupTask'
      t = WarmupTask.find_by(id: id); t ? [t.account_id, nil] : [nil, nil]
    when 'kol_message'
      m = KolMessage.find_by(id: id); m ? [m.account_id, nil] : [nil, nil]
    when 'comment_task'
      c = CommentTask.find_by(id: id); c ? [c.account_id, nil] : [nil, nil]
    else
      model = model_name.safe_constantize
      return [nil, nil] unless model && model < ApplicationRecord
      t = model.find_by(id: id)
      return [nil, nil] unless t
      aid = t.respond_to?(:account_id) ? t.account_id : nil
      bid = t.respond_to?(:browser_id) ? t.browser_id : nil
      [aid, bid]
    end
  end

  def self.record_error_screenshot(ref, message, shot)
    account_id, browser_id = resolve_ref_owner(ref)
    ErrorScreenshot.record!(
      ref: ref,
      task_type: task_type_from_ref(ref),
      account_id: account_id,
      browser_id: browser_id,
      error_msg: message,
      screenshot_url: shot
    )
  end

  # 发布任务回调：按模型名 + id 定位任务，复用 TaskReportHelper 更新状态 + 写日志
  def self.handle_publish(model_name, id, status, message)
    task_model = model_name.safe_constantize
    unless task_model.is_a?(Class) && task_model < ApplicationRecord && WorkMode.for_model(task_model)
      # ref 指向的不是本系统的任务模型：说明该任务不是 account_sys 下发的（如外部系统直接调用机器端接口后回传），
      # 静默忽略即可，不当作错误返回。
      Rails.logger.info "[BrowserTaskResult] 非本系统任务（model=#{model_name.inspect} id=#{id}），忽略"
      return { type: 'success', message: '非本系统任务，忽略' }
    end

    task = task_model.find_by(id: id)
    return { type: 'success', message: '任务不存在，忽略' } unless task

    # 状态守卫：任务已被释放/重置（非 executing）时，迟到的回调不再回写，
    # 避免把已释放（account_id 清空）的任务改回 success 触发 account_id 必填校验。
    unless task.executing?
      Rails.logger.info "[BrowserTaskResult] 任务 #{model_name}##{id} 当前状态=#{task.status}（非执行中），忽略迟到回调"
      return { type: 'success', message: '任务非执行中，忽略迟到回调' }
    end

    snapshot_account_id = task.account_id
    snapshot_browser_id = task.browser_id

    if status == 'success'
      Rails.logger.info "[BrowserTaskResult] 任务 #{model_name}##{id} 成功"
      TaskReportHelper.update_task_status(task, 'success')
      TaskReportHelper.create_task_log(task, 'success', snapshot_account_id, snapshot_browser_id, nil, nil, 'ag_center')
    else
      Rails.logger.error "[BrowserTaskResult] 任务 #{model_name}##{id} 失败: #{message}"
      TaskReportHelper.update_task_status(task, 'error', message)
      TaskReportHelper.create_task_log(task, 'error', snapshot_account_id, snapshot_browser_id, message, nil, 'ag_center')
    end

    { type: 'success', message: '已更新任务状态' }
  end

  # Reddit 养号/状态检测回调：按 id 定位 RedditNurtureState，回写状态分类 + 累计次数。
  # 无论机器端 status 是 success 还是 error，都按 message（info）做状态分类，
  # 因为 Reddit 的「状态检测」在各类结果下都算检测完成，只是检测到的状态不同。
  def self.handle_reddit_nurture(id, status, message)
    state = RedditNurtureState.find_by(id: id)
    return { type: 'success', message: 'Reddit 养号状态不存在，忽略' } unless state

    # 机器端 status=success 表示检测通过（正常登录）；非 success 时才按 info 关键词分类。
    # 注意：机器端目前有时只回 status 不回 message（info 为空），必须依赖 status 兜底，否则会误判为 unknown。
    result = if status.to_s == 'success'
               'normal'
             else
               RedditNurtureScheduler.classify(message.to_s)
             end

    RedditNurtureLog.create!(
      reddit_nurture_state_id: state.id,
      browser_id: state.browser_id,
      result: result,
      info: message,
      machine: state.browser&.machine_host,
      executed_at: Time.current
    )

    state.update!(
      status: result,
      last_info: message,
      last_nurture_at: Time.current,
      nurture_count: state.nurture_count.to_i + 1,
      nurturing: false
    )

    Rails.logger.info "[BrowserTaskResult] Reddit 养号 #{state.profile_name} 回调：#{result}"
    { type: 'success', message: '已更新 Reddit 养号状态' }
  end

  # 养号回调：更新 WarmupTask + warmup_profile
  def self.handle_warmup(id, status, message)
    warmup_task = WarmupTask.find_by(id: id)
    return { type: 'success', message: '养号任务不存在，忽略' } unless warmup_task

    account = warmup_task.account

    if status == 'success'
      duration_minutes = extract_duration(message)
      warmup_task.update!(status: :success, executed_at: Time.current, error_msg: message, duration_minutes: duration_minutes)
      if account
        profile = account.warmup_profile || account.create_warmup_profile
        profile.update!(last_warmup_at: Time.current, warmup_status: 'success')
      end
      Rails.logger.info "[BrowserTaskResult] 养号 WarmupTask##{id} 成功"
    else
      warmup_task.update!(status: :failed, error_msg: message, executed_at: Time.current)
      if account
        # 养号失败命中账号/网络异常 → 全局封禁（发布/采集/私信/养号统一口径）
        TaskReportHelper.check_account_abnormal(account.id, message, source_action: '养号')
        profile = account.warmup_profile || account.create_warmup_profile
        profile.update!(warmup_status: 'failed', last_warmup_at: Time.current)
      end
      Rails.logger.error "[BrowserTaskResult] 养号 WarmupTask##{id} 失败: #{message}"
    end

    { type: 'success', message: '已更新养号任务状态' }
  end

  # 采集回调：发文数据已由机器端通过 /api/v1/post_stats 回传落库，此处仅记录；
  # 但采集失败若命中账号/网络异常（未登录、代理失效、人机验证等），需全局封禁账号；
  # 非账号异常（机器卡/浏览器临时打不开/任务中断）则重置 last_fetch_attempted_at，
  # 让下一轮采集不再被 cooldown 退避跳过，能尽快重采。
  def self.handle_fetch(ref, status, message, result = nil)
    # 顶层失败：机器端直接返回任务失败（老逻辑）
    if status != 'success'
      account_id = ref.to_s.split(':', 2).last.to_i
      if account_id > 0
        if TaskReportHelper.account_abnormal_error?(message)
          TaskReportHelper.check_account_abnormal(account_id, message, source_action: '采集')
        else
          Account.where(id: account_id).update_all(last_fetch_attempted_at: nil)
        end
      end
    end

    # 机器端顶层 status 可能是 success，但 result 里会对某个账号标记 abnormal（如退出登录）。
    # 逐项解析账号级结果，命中账号异常则触发封禁。
    items = result.is_a?(Array) ? result : (result.is_a?(Hash) ? [result] : [])
    items.each do |item|
      next unless item.is_a?(Hash)
      aid = item['account_id'].to_i
      err = item['error_info'].to_s
      abnormal = item['status'].to_s == 'abnormal'
      next if aid <= 0 || !abnormal || err.blank?

      if TaskReportHelper.account_abnormal_error?(err)
        TaskReportHelper.check_account_abnormal(aid, err, source_action: '采集')
      else
        # 账号级异常但非账号/网络问题（无发文、无内容等）→ 重置采集退避，尽快重采
        Account.where(id: aid).update_all(last_fetch_attempted_at: nil)
      end
    end

    Rails.logger.info "[BrowserTaskResult] 采集回调 ref=#{ref} status=#{status} message=#{message}"
    { type: 'success', message: '已记录采集完成' }
  end

  # 发私信回调：按 KolMessage id 定位，复用 KolOutreachApi.apply_send_result
  def self.handle_kol_send(id, status, message)
    kol_message = KolMessage.find_by(id: id)
    return { type: 'success', message: '私信记录不存在，忽略' } unless kol_message

    if status == 'success'
      KolOutreachApi.apply_send_result(kol_message, success: true)
    else
      reason = classify_browser_send_failure(message)
      case reason
      when :account_risk
        # 我方账号异常（未登录/封禁）：休眠账号（永久）
        KolOutreachApi.apply_send_result(kol_message, success: false, error: message.presence, reason: 'account_risk')
      when :target_invalid
        # 对方不接收私信：停用联系方式（不休眠账号）；停用后若已无可私信渠道 → 置「无法联系」
        KolOutreachApi.apply_send_result(kol_message, success: false, error: message.presence, reason: 'network')
        contact = kol_message.kol_contact
        contact&.update!(status: :disabled)
        kol = kol_message.kol
        kol.update!(status: :unreachable, next_action_at: nil) if kol && !kol.has_outreachable_contacts?
      else
        # 系统原因（页面改版/超时等）：既不是账号问题、也不是对方问题，
        # 不停用联系方式、不休眠账号，回 pending 稍后重试（等机器端修复）
        KolOutreachApi.apply_send_result(kol_message, success: false, error: message.presence, reason: 'network')
      end
    end
    { type: 'success', message: '已更新私信发送状态' }
  end

  # 评论回调：按 CommentTask id 定位，更新评论执行结果（成功/失败 + 执行时间）
  def self.handle_comment(id, status, message)
    task = CommentTask.find_by(id: id)
    return { type: 'success', message: '评论任务不存在，忽略' } unless task

    if status == 'success'
      task.update!(status: :success, executed_at: Time.current, error_msg: nil)
    else
      task.update!(status: :failed, executed_at: Time.current, error_msg: message.presence || '评论失败')
    end

    # 同步更新「异步任务」页本地登记明细（BrowserTaskRecord）里的评论任务状态
    BrowserTaskRecord.mark_result!(task.machine_task_id.to_s, status, message)

    { type: 'success', message: '已更新评论执行状态' }
  end

  # 浏览器通道发私信失败分类
  # 机器端新版返回带结构化前缀（优先），旧版无前缀时按关键词兜底。
  # @return [Symbol]
  #   :account_risk   我方账号异常（[account]）→ 休眠 + 封禁账号
  #   :target_invalid 对方不接收私信（[recipient]）→ 停用联系方式
  #   :environment    系统原因（[system]）/页面改版等 → 保留联系方式稍后重试，不停用、不休眠
  def self.classify_browser_send_failure(message)
    msg = message.to_s

    # 1. 机器端新版结构化前缀（精确区分三类，优先）
    return :account_risk if msg.start_with?('[account]')
    return :target_invalid if msg.start_with?('[recipient]')
    return :environment if msg.start_with?('[system]')

    # 2. 旧版兜底：按关键词判断（兼容未升级的机器端 / 历史数据）
    return :account_risk if TaskReportHelper.account_abnormal_error?(msg)
    return :target_invalid if msg.match?(TARGET_INVALID_RE)
    :environment
  end

  # 「对方不可达」明确关键词：链接失效/页面删除/私信关闭等对方侧问题。
  # 注意：「未找到 XX 按钮/元素」这类选择器失败不再判对方问题——很可能是页面改版导致，归环境问题重试。
  TARGET_INVALID_RE = /链接失效|链接有误|链接错误|页面已删除|页面不存在|主页不存在|账号不存在|私信关闭|私信未开启|无法私信|不能私信|对方关闭|对方拒绝|拒绝私信|DM\s*(closed|disabled)|message\s*disabled|IG_MSG2/i

  # 查回复回调：按 KolContact id 定位，从 result 提取 replies
  def self.handle_kol_reply(id, status, _message, result)
    contact = KolContact.find_by(id: id)
    return { type: 'success', message: '联系方式不存在，忽略' } unless contact

    return { type: 'success', message: '已记录（无回复）' } unless status == 'success'

    replies = result.is_a?(Hash) ? (result['replies'] || result[:replies]) : nil
    KolOutreachApi.apply_reply_result(contact, replies)
    { type: 'success', message: '已更新回复状态' }
  end

  # postforme 授权回调：机器端打开授权页后用户完成 OAuth，status=success 表示「已点击授权、页面已跳转」。
  # 立即查 postforme 反查 social_account_id 加速确认；若 postforme 数据尚未就绪（confirm 返回 nil），
  # 交给 PostformeStatusPoller 的 1 分钟轮询兜底，不报错。
  def self.handle_postforme_auth(id, status)
    return { type: 'success', message: '授权任务未成功，忽略' } unless status == 'success'

    account = Account.find_by(id: id)
    return { type: 'success', message: '账号不存在，忽略' } unless account

    result = PostformeAuthService.confirm_authorization(account)
    if result
      Rails.logger.info "[BrowserTaskResult] postforme 授权确认成功 account=#{id} social_account_id=#{result[:social_account_id]}"
    else
      Rails.logger.info "[BrowserTaskResult] postforme 授权回调已收到，但 postforme 数据未就绪，等待轮询器兜底 account=#{id}"
    end
    { type: 'success', message: '已处理授权回调' }
  end

  # postpeer 授权回调：机器端打开授权页后用户完成 OAuth，status=success 表示「已点击授权、页面已跳转」。
  # 立即查 postpeer 反查 accountId 加速确认；若 postpeer 数据尚未就绪，交给 PostpeerStatusPoller 轮询兜底。
  def self.handle_postpeer_auth(id, status)
    return { type: 'success', message: '授权任务未成功，忽略' } unless status == 'success'

    account = Account.find_by(id: id)
    return { type: 'success', message: '账号不存在，忽略' } unless account

    result = PostpeerAuthService.confirm_authorization(account)
    if result
      Rails.logger.info "[BrowserTaskResult] postpeer 授权确认成功 account=#{id} peer_account_id=#{result[:peer_account_id]}"
    else
      Rails.logger.info "[BrowserTaskResult] postpeer 授权回调已收到，但 postpeer 数据未就绪，等待轮询器兜底 account=#{id}"
    end
    { type: 'success', message: '已处理授权回调' }
  end

  # 从养号返回信息里提取总时长（秒）→ 分钟，如 "总时长 720 秒, ..."
  def self.extract_duration(info)
    return nil unless info.to_s =~ /总时长\s*(\d+)\s*秒/
    ($1.to_i / 60.0).round(1)
  end
end
