set :environment, :development

# set :output, "log/pending_task.log"
# every :day, at: '15:50' do
#   runner 'TaskScheduler.pending_task'
# end

# 每天 00:30 一次性下发所有「今日未采集」的账号到各机器（不限额、不退避），
# 机器端任务队列排队、空闲时逐个消化直到全部采完；任务已落 SQLite 重启不丢，
# 中断暂停由 MachinePauseMonitor resume 兜底。白天穿插采集（10/40 分）作兜底补采。
set :output, "log/postdatas_fetch.log"
every :day, at: '00:30' do
  runner 'PostDatas.fetch_all_uncollected'
end

# ==================== 空闲机器穿插采集 ====================
# 每小时 10 分、40 分检查一次：机器端所有任务（采集/养号/私信/发布）都空闲时，
# 对空闲机器补采「今日未更新」的账号（每台 6 个），把 00:30 一次性下发后漏采/中断的补齐。
# 选 10 分/40 分避开整点任务下发，避免和发布/养号撞车。
set :output, "log/postdatas_idle_fetch.log"
every :hour, at: [10, 40] do
  runner 'PostDatas.fetch_idle_machines'
end
# 做数字货币视频
# set :output, "log/heygen_crypto_video_pipeline.log"
# every :day, at: '07:10' do
#   runner 'Heygen.run_crypto_video_pipeline'
# end
# 获取数字货币视频生成结果
# set :output, "log/heygen_fetch_video_info.log"
# every :day, at: '07:40' do
#   runner 'Heygen.fetch_video_info'
# end

# ==================== 异步任务超时兜底 ====================
# 每 10 分钟检查一次：下发超时（45 分钟）仍无回调的异步任务，主动查机器端真实状态补结果或重置
set :output, "log/task_timeout_check.log"
every 10.minutes do
  runner 'TaskScheduler.check_timeout_tasks'
end

# ==================== 统一异步任务对账 ====================
# 每 5 分钟对账一次：下发超时（按 config/async_task_timeouts.yml 各类型阈值）仍未回调的任务，
# 先探测机器 /health（离线整机跳过），再查机器端真实状态补处理/重置。
set :output, "log/async_task_reconciler.log"
every 5.minutes do
  runner 'AsyncTaskReconciler.run'
end

# ==================== Undetectable 暂停任务自动恢复 ====================
# 每 5 分钟检查各机器是否有「因 Undetectable 未启动而暂停」的任务：
#   有 → 调 POST /tasks/resume 自动恢复（熔断已清 + Undetectable 可用时，机器端会重放发布类任务）；
#   非发布类（养号/采集/私信）由本任务重新下发；超过 20 分钟仍未恢复 → 用 agic_zyt 发一次钉钉告警。
set :output, "log/machine_pause_monitor.log"
every 5.minutes do
  runner 'MachinePauseMonitor.run'
end


# ==================== 运营机器离线监测 ====================
# 每 5 分钟探测所有机器的 /health，机器离线超过 10 分钟用 agic_zyt 发一次钉钉告警；
# 发布入口本身已做离线短路（PublishScheduler.run 探测 /health 跳过离线机器）。
set :output, "log/machine_offline_monitor.log"
every 5.minutes do
  runner 'MachineOfflineMonitor.run'
end


# ==================== 平台分批发布配置 ====================
# Instagram: 8:00 发布，7:50 分配资源
set :output, "log/taskscheduler_assignresources_instagram.log"
every :day, at: '08:55' do
  runner "TaskScheduler.assign_resources(platform: 'instagram')"
end

set :output, "log/publishscheduler_run_instagram.log"
every :day, at: '9:00' do
  runner "PublishScheduler.run(platform: 'instagram')"
end

# Twitter: 12:00 发布，11:50 分配资源
set :output, "log/taskscheduler_assignresources_twitter.log"
every :day, at: '11:50' do
  runner "TaskScheduler.assign_resources(platform: 'twitter')"
end

set :output, "log/publishscheduler_run_twitter.log"
every :day, at: '12:00' do
  runner "PublishScheduler.run(platform: 'twitter')"
end

# YouTube: 每天14:00发布，13:50分配资源
set :output, "log/taskscheduler_assignresources_youtube.log"
every :day, at: '13:50' do
  runner "TaskScheduler.assign_resources(platform: 'youtube')"
end

set :output, "log/publishscheduler_run_youtube.log"
every :day, at: '14:00' do
  runner "PublishScheduler.run(platform: 'youtube')"
end

# YouTube postforme 渠道补发：postforme 的 YouTube 发文全账号共享配额，
# 14:00 发布窗口内 postforme 易触发「请求次数太多」限流，
# 统一延迟到 16:00 后补发（attempt_postforme_task 在 16 点前会跳过 postforme 渠道任务）。
set :output, "log/publishscheduler_run_youtube_postforme.log"
every :day, at: '16:00' do
  runner "PublishScheduler.run(platform: 'youtube')"
end

# TikTok: 17:55 发布，17:50 分配资源
set :output, "log/taskscheduler_assignresources_tiktok.log"
every :day, at: '17:50' do
  runner "TaskScheduler.assign_resources(platform: 'tiktok')"
end

set :output, "log/publishscheduler_run_tiktok.log"
every :day, at: '17:55' do
  runner "PublishScheduler.run(platform: 'tiktok')"
end

# Facebook: 20:00 发布，19:50 分配资源
set :output, "log/taskscheduler_assignresources_facebook.log"
every :day, at: '19:40' do
  runner "TaskScheduler.assign_resources(platform: 'facebook')"
end

set :output, "log/publishscheduler_run_facebook.log"
every :day, at: '19:45' do
  runner "PublishScheduler.run(platform: 'facebook')"
end

# 每日补充发布
set :output, "log/taskscheduler_assignresources.log"
every :day, at: '20:00' do
  runner "TaskScheduler.assign_resources"
end

set :output, "log/publishscheduler_run.log"
every :day, at: '20:05' do
  runner "PublishScheduler.run"
end

# RedNote 关键词任务状态同步（每30分钟）
set :output, "log/red_note_sync.log"
every 30.minutes do
  runner 'RedNoteApiService.sync_all_pending'
end

# RedNote 随机创建任务（每3小时，从未启动中随机取1~4条）
set :output, "log/red_note_random_tasks.log"
every 3.hours do
  runner 'RedNoteApiService.random_create_tasks'
end


# ==================== 花生资源队列推送 ====================
# 每小时扫描已完成（status=3）且未推送的花生关键词，推送到花生资源队列
set :output, "log/huasheng_queue_scheduler.log"
every 1.hour do
  runner 'HuashengQueueScheduler.run'
end

# ==================== NotebookLM 资源队列推送 ====================
# 每小时扫描已完成（status=3）且未推送的 NotebookLM 关键词，推送到 NotebookLM 资源队列
set :output, "log/notebooklm_queue_scheduler.log"
every 1.hour do
  runner 'NotebooklmQueueScheduler.run'
end


# ==================== 养号任务配置 ====================
# 每晚 21:00 - 次日 01:00 每小时一轮，按 browser.machine_ip 分组，多台机器并行运行、互不影响。
# - 每轮每台机器最多下发 5 个账号（MAX_ACCOUNTS_PER_MACHINE），按顺序轮转、每轮不重复
# - 机器IP在浏览器页面动态管理，无需改代码
set :output, "log/warmup_scheduler.log"
every :day, at: ['22:00', '23:00', '00:00'] do
  runner 'WarmupScheduler.run'
end

# 养号卡死兜底：每小时回收「卡在 executing 超过 3 小时仍无回调」的养号任务（机器中断/重启/丢失），
# 标 failed 释放账号，下一轮重新养号。
set :output, "log/warmup_stuck_recovery.log"
every 1.hour do
  runner 'WarmupScheduler.recover_stuck_tasks'
end


# ==================== Reddit 养号 ====================
# 每小时 05 分：逐台机器（机器A/机器B）检查是否有执行中任务，无则各下发 6 个状态正常的账号，
# 按「最久未养号优先」轮转。
set :output, "log/reddit_nurture.log"
every :hour, at: 5 do
  runner 'RedditNurtureScheduler.run'
end


# ==================== KOL 自动化触达与管理 ====================
# 每小时扫描待联系/联系中队列：发消息、切换联系方式、处理监测到期
# 【临时停用 2026-12-31】暂停定时联系 KOL（KolScheduler.run），后续再恢复。
# set :output, "log/kol_scheduler.log"
# every 1.hour do
#   runner 'KolScheduler.run'
# end

# 每 6 小时检查联系中的 KOL 是否回复（内部按 next_poll_at 衰减 12h/24h/72h）
set :output, "log/kol_reply_poller.log"
every 6.hours do
  runner 'KolReplyPoller.run'
end

# KOL 私信发送超时兜底：每小时把「下发超过6小时仍未反馈」的待发送私信标记为「发送超时」
set :output, "log/kol_send_timeout.log"
every 1.hour do
  runner 'KolScheduler.process_send_timeouts'
end


# ==================== 大V评论互动 ====================
# 每半小时获取大V最新发文，为数字货币领域 X 账号生成定制评论并下发评论任务
set :output, "log/comment_scheduler.log"
every 1.hour do
  runner 'CommentScheduler.run'
end


# ==================== 花生视频 抖音/视频号 自动发布 ====================
# 每天下午 16:00 获取一条「执行完成」的花生关键词，发布到抖音、视频号，结果钉钉通知
set :output, "log/domestic_huasheng_publish_worker.log"
every :day, at: '16:00' do
  runner 'DomesticHuashengPublishWorker.run'
end


# ==================== 发布状况日报 ====================
# 每天晚上 20:00 统计前一日（昨天）各平台正常状态账号数与发文数（对比前天，前天无快照则以昨日数值为基准），推送到钉钉「发布状况」群
set :output, "log/publish_status_report.log"
every :day, at: '09:30' do
  runner 'PublishStatusReport.run'
end

# ==================== 每日发布对账兜底 ====================
# 每天 21:30 对当天「尚未被发布链路当场记录」的账号跑兜底补缺（agent/无浏览器/有资源未发等），
# 供「发布对账」页（/admin/account_publish_dailies）按日期回溯。当场记录优先，这里只补缺、不覆盖。
set :output, "log/account_publish_daily.log"
every :day, at: '21:30' do
  runner 'AccountPublishDaily.backfill!(Date.today)'
end


# ==================== 抖音/视频号 账号登录状态检查 ====================
# 每天凌晨 15:30 检查两个平台账号是否登录，未登录时通过钉钉提醒
set :output, "log/domestic_login_status.log"
every :day, at: '15:00' do
  runner 'DomesticLoginStatusChecker.run'
end

# ==================== postforme 状态轮询 ====================
# 每 1 分钟轮询：授权中的账号 + 处理中的发布任务，查 postforme 回写终态
# （有未确认记录才实际调 postforme，否则空转）
set :output, "log/postforme_status_poller.log"
every 1.minute do
  runner 'PostformeStatusPoller.run'
end

# ==================== postpeer 状态轮询 ====================
# 每 1 分钟轮询：授权中的账号 + 处理中的发布任务，查 postpeer 回写终态
# （有未确认记录才实际调 postpeer，否则空转）
set :output, "log/postpeer_status_poller.log"
every 1.minute do
  runner 'PostpeerStatusPoller.run'
end

# ==================== X（Twitter）API 发布轮询 ====================
# 每 5 分钟轮询「处理中」的 X 发布：查媒体处理状态 → 完成则发推回写终态
set :output, "log/x_post_poller.log"
every 5.minute do
  runner 'XPostPoller.run'
end

# ==================== 各平台发布窗口后自动补发（已废弃） ====================
# 原 retry_loop 的「事后跨轮补发」已移除，改为「失败回调即时重试」：
# 发布任务失败写日志后，立即对该账号同一条视频换下一渠道重发（渠道链：浏览器×2 → API），
# 渠道链三层走完仍失败则任务置 failed 人工介入。见 TaskReportHelper.update_task_status 触发逻辑。


# ==================== X（Twitter）API token 刷新 ====================
# access_token 约 2 小时过期，每 30 分钟刷新一次快过期的（refresh_token 失效则标记需重新认证）
set :output, "log/x_token_refresh.log"
every 30.minutes do
  runner 'XAuthService.refresh_all'
end

# ==================== X（Twitter）授权自动续期 ====================
# 每天早上 7 点：检测 Twitter 平台、状态正常但 X 授权无效的账号，自动发起授权
# （授权完成后由公网 /callback 自动完成认证，无需人工点击）
set :output, "log/x_auth_auto_authorize.log"
every :day, at: '07:00' do
  runner 'XAuthService.auto_authorize_expired_accounts'
end

# ==================== 客户托管账号自动发布 ====================
# 每天 7:00 开始，遍历「托管中 + 已配置渠道 + 已授权」的托管账号：
#   按账号「资源队列 + 主题 + 平台」取一条成品生成发布任务并发布；
#   每处理完一个账号主动 sleep 30 秒（第三方 API 内部另有 30 秒节流兜底），避免触发限流。
set :output, "log/hosting_publish_scheduler.log"
every :day, at: '7:00 am' do
  runner 'HostingPublishScheduler.run'
end

# ==================== 搬运下载优先级重建 ====================
# 每晚 23:00 统计「搬运剪映 + 搬运混剪 + 纯搬运」各主题库存可用天数，
# 按无库存→低天数→高天数排序写文件，供 move_videos/fetch_for_download 下载源视频时按此顺序取主题。
set :output, "log/download_theme_order.log"
every :day, at: '23:00' do
  runner 'MoveVideo.rebuild_download_order!'
end

# ==================== 剪映生产优先级 ====================
# 每晚 23:00 统计「剪映」与「搬运剪映」两个模式（共享同一生产资源）的成品库存，
# 判断哪个模式更缺资源，写 storage/production_priority.json 告知生产方优先制作哪个模式/主题。
set :output, "log/production_priority.log"
every :day, at: '23:00' do
  runner 'ProductionPriority.rebuild!'
end

# ==================== 视频存储清理 ====================
# 每周日下午 14:00（避开各平台发布窗口）：
#   ① clean_published_queues：清成品资源队列中「无账号平台的孤儿记录」+「全终态成片的 OSS 文件」
#   ② clean_source_videos：清「剪映+混剪双线都完成」的源视频 raw OSS 文件
set :output, "log/storage_cleaner.log"
every :sunday, at: '14:00' do
  runner 'StorageCleaner.clean_published_queues(dry_run: false)'
  runner 'StorageCleaner.clean_source_videos(dry_run: false)'
  runner 'StorageCleaner.clean_external_resources(dry_run: false)'
end

# ==================== 外部采集系统 ====================
# 每天凌晨 2:00 部署「外部采集」账号（Account 开关开 + 托管账号有 user_id）到外部采集系统触发采集
set :output, "log/external_stats_fetcher.log"
every :day, at: '2:00 am' do
  runner 'ExternalStatsFetcher.deploy'
end

# 每天下午 15:00 拉取外部采集系统的采集结果并落库（部署后约 13 小时，给采集系统留足时间）
set :output, "log/external_stats_fetcher_pull.log"
every :day, at: '15:00' do
  runner 'ExternalStatsFetcher.pull'
end

