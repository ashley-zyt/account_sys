# X（Twitter）API 发布轮询器。
#
# 拉模式完成 X 发布（不依赖 webhook）：每 1 分钟轮询「处理中」的 XPost，
#   1. 查媒体处理状态（视频转码中 → pending/in_progress；完成 → succeeded；失败 → failed）
#   2. 处理完成则发推（POST /2/tweets），回写本系统任务 success/failed
#
# 与 postforme 同构：XPublisher 负责「提交」（下载+上传+FINALIZE），本模块负责「完成」（轮询+发推）。
module XPostPoller
  # 进程锁：单轮轮询要逐条查 X 媒体状态 + 发推，处理多条时耗时会超过 5 分钟，
  # cron 每 5 分钟拉起会产生多个并发轮询进程 → 同一个 XPost 被重复发推（第一次成功、
  # 第二次被 X 判「重复内容」拒绝），导致已 success 的任务又被 mark_failed 覆盖，
  # 最终任务 failed、has_posted_today 失效 → 账号一天被重复分配多次。
  # 用文件锁保证同一时刻只有一个轮询进程在跑，抢不到锁的直接退出（与 postforme_status_poller 同构）。
  LOCK_FILE = File.join(Rails.root, 'tmp', 'pids', 'x_post_poller.lock')

  # 统一入口：轮询所有「处理中」的 X 发布
  def self.run
    File.open(LOCK_FILE, File::CREAT | File::RDWR) do |f|
      return unless f.flock(File::LOCK_EX | File::LOCK_NB)

      XPost.where(status: :processing).find_each do |xp|
        complete(xp)
      rescue => e
        Rails.logger.error "[XPostPoller] 处理 XPost##{xp.id} 异常: #{e.message}"
      end
    end
  end

  # 处理单条「处理中」的 X 发布
  def self.complete(xp)
    return if xp.media_id.blank?

    task = xp.task
    return unless task

    account = task.account
    return unless account&.x_credential&.authorized?

    token = XAuthService.access_token_for(account)
    return if token.blank?

    # 1. 查媒体处理状态
    resp = XApi.media_upload_status(access_token: token, media_id: xp.media_id)
    return unless XApi.success?(resp)  # 查询失败（网络抖动等）→ 下轮再试

    body = resp[:body].is_a?(Hash) ? resp[:body] : {}
    data = body['data'].is_a?(Hash) ? body['data'] : {}
    info = data['processing_info']
    state = info.is_a?(Hash) ? info['state'].to_s : ''

    case state
    when 'succeeded', ''
      # 处理完成（或无 processing_info，视为已完成）→ 发推
      tweet_resp = XApi.create_tweet(access_token: token, text: tweet_text(task), media_ids: [xp.media_id])
      unless XApi.success?(tweet_resp)
        mark_failed(xp, task, "X 发推失败：#{XApi.extract_error(tweet_resp)}", tweet_resp[:raw].to_s)
        return
      end
      tweet_id = tweet_resp[:body].is_a?(Hash) ? tweet_resp[:body].dig('data', 'id').to_s : ''
      mark_success(xp, task, tweet_id)
    when 'failed'
      err = info.is_a?(Hash) ? info.dig('error', 'message').to_s : ''
      mark_failed(xp, task, "X 视频处理失败：#{err.presence || 'unknown'}", resp[:raw].to_s)
    else
      # pending / in_progress → 下轮再查
    end
  end

  # 发布成功：回写任务 success + 写日志 + 记录 tweet_id
  def self.mark_success(xp, task, tweet_id)
    # 幂等保护：并发进程可能同时处理同一条 processing 记录。用「processing → success」原子更新
    # 抢占终态回写权，抢不到（已被其他进程处理）直接跳过，避免同一 XPost 重复发推、重复写日志。
    updated = XPost.where(id: xp.id, status: :processing).update_all(
      status: XPost.statuses[:success],
      tweet_id: tweet_id,
      updated_at: Time.current
    )
    return if updated.zero?

    snapshot_account_id = task.respond_to?(:account_id) ? task.account_id : nil
    snapshot_browser_id = task.respond_to?(:browser_id) ? task.browser_id : nil

    TaskReportHelper.update_task_status(task, 'success')
    TaskReportHelper.create_task_log(task, 'success', snapshot_account_id, snapshot_browser_id, nil, nil, 'x_api')
    Rails.logger.info "[XPostPoller] 任务 #{task.class.name}##{task.id} 发布成功（tweet_id=#{tweet_id}）"
  end

  # 发布失败：回写任务失败（资源队列任务会按失败分类处理）+ 写日志
  def self.mark_failed(xp, task, error_msg, raw_response = nil)
    # 幂等保护：同 mark_success，只允许一个进程完成 processing → failed 的回写，
    # 防止已 success 的任务被重复发推失败后降级（导致账号一天被重复分配多次）。
    updated = XPost.where(id: xp.id, status: :processing).update_all(
      status: XPost.statuses[:failed],
      error_msg: error_msg,
      updated_at: Time.current
    )
    return if updated.zero?

    snapshot_account_id = task.respond_to?(:account_id) ? task.account_id : nil
    snapshot_browser_id = task.respond_to?(:browser_id) ? task.browser_id : nil

    TaskReportHelper.update_task_status(task, 'error', error_msg)

    begin
      TaskReportHelper.create_task_log(task, 'error', snapshot_account_id, snapshot_browser_id, error_msg, raw_response, 'x_api')
    rescue => e
      Rails.logger.error "[XPostPoller] 写失败 task_log 异常 #{task.class.name}##{task.id}: #{e.class} #{e.message}\n#{e.backtrace.first(6).join("\n")}"
    end

    Rails.logger.error "[XPostPoller] 任务 #{task.class.name}##{task.id} 发布失败（media_id=#{xp.media_id}）：#{error_msg}"
  end

  # 推文文案：优先用完整 text（传什么发什么，不截断），无 text 才回退 title；再追加金融免责声明
  def self.tweet_text(task)
    text = if task.respond_to?(:text) && task.text.present?
             task.text.to_s
           else
             task.title.to_s
           end
    text = FinancialDisclaimer.append(text) if task.respond_to?(:theme) && FinancialDisclaimer.applies_to?(task.theme)
    text
  end
end
