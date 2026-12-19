# -*- coding: utf-8 -*-
# 将因「远端机器断开 / 网络故障」导致失败或降级的发布任务，重置为 pending 待分配。
#
# 背景：运营机器程序停了（访问不通）时，PublishScheduler 仍会逐个任务去撞这台死机器，
#       任务因连接失败被置 failed（或降级 waiting_publish）并累计 failure_count。
#       这些失败是「机器问题」而非「资源问题」，需要清零失败次数、回 pending 重新参与分配。
#
# 用法：
#   bundle exec rails runner scripts/reset_disconnected_failed_tasks.rb           # 预览（只统计 + 打印样例，不改数据）
#   bundle exec rails runner scripts/reset_disconnected_failed_tasks.rb confirm   # 执行
#   默认只处理「今日失败」的任务（按 updated_at 判定失败发生时间）。
#
# 处理逻辑（每个资源队列模型）：
#   筛选 status IN (failed, waiting_publish) 且 error_msg 匹配「网络/远端断开」关键词的任务，
#   重置为 status=pending、failure_count=0，并清空 account_id / browser_id / start_at / error_msg。
#   同时释放对应 TaskAssignment 归属快照（只标记、不删除，供迟到的回调认领）。
#
# 判定边界：只匹配「网络连接失败」关键词，不碰「资源失效」（download failed: HTTP 404 /
#   media failed 等）—— 那些重置了也发不出去，保持 failed 终态。

# 「远端/网络断开」关键词：命中即认为是机器/网络问题，不是资源本身的问题
CONNECTION_ERROR_KEYWORDS = [
  'Connection refused',            # Errno::ECONNREFUSED
  'Failed to open TCP connection', # SocketError / 建连失败
  'No route to host',              # Errno::EHOSTUNREACH
  'execution expired',             # Net::OpenTimeout / Net::ReadTimeout 的 message
  'getaddrinfo',                   # DNS 解析失败
  'Name or service not known',     # SocketError（DNS）
  'Connection reset',              # Errno::ECONNRESET
  'end of file reached',           # 连接被对端关闭
  '单任务超出十分钟异常结束',        # execute_task 的 Net::ReadTimeout 文案
  'context deadline exceeded',      # 机器端 Go 上下文超时
  '迁移香港 bucket 失败',           # 迁移香港 OSS 超时
  'Net::OpenTimeout',
  'Net::ReadTimeout'
].freeze

# 需要重置的状态（executing 卡死的交给 TaskScheduler.check_timeout_tasks 兜底，这里不碰）
TARGET_STATUSES = %w[failed waiting_publish].freeze

# 只处理「今日失败」的任务：失败动作（fail_task_terminal / downgrade_task）都会刷新 updated_at
TODAY_RANGE = Date.today.beginning_of_day..Date.today.end_of_day

confirm_mode = ARGV[0] == 'confirm'
models = WorkMode.resource_modes.map(&:task_model_class)

def connection_scope(model)
  target = model.statuses.values_at(*TARGET_STATUSES).compact
  return nil if target.empty?

  cond  = CONNECTION_ERROR_KEYWORDS.map { |kw| 'error_msg LIKE ?' }.join(' OR ')
  binds = CONNECTION_ERROR_KEYWORDS.map { |kw| "%#{kw}%" }
  model.where(status: target, updated_at: TODAY_RANGE).where(cond, *binds)
end

puts "===== 远端断开失败任务重置（#{confirm_mode ? '执行' : '预览'}）====="
puts "时间范围：今日 #{Date.today}（按 updated_at 判定失败发生时间）"
puts "匹配关键词：#{CONNECTION_ERROR_KEYWORDS.join(' / ')}"
puts "目标状态：#{TARGET_STATUSES.join(' / ')}"
puts ""

rows = []   # [model, scope, task_uuids, count]
total = 0

models.each do |model|
  scope = connection_scope(model)
  next if scope.nil?

  count = scope.count
  uuids = scope.pluck(:task_uuid).compact
  rows << [model, scope, uuids, count]
  total += count
  puts format('  %-20s %d 条', model.name, count)
end

puts ""
puts "合计：#{total} 条"

# 打印 error_msg 样例（去重），便于人工核对筛选是否准确
puts ""
puts "===== error_msg 样例（去重，最多 10 条）====="
samples = []
models.each do |model|
  scope = connection_scope(model)
  next if scope.nil?
  scope.limit(20).pluck(:error_msg).each { |m| samples << m }
end
samples.compact.map(&:to_s).uniq.first(10).each_with_index do |m, i|
  puts "  #{i + 1}. #{m[0, 120]}"
end

unless confirm_mode
  puts ""
  puts "这是预览，未做任何修改。确认无误后执行："
  puts "  bundle exec rails runner scripts/reset_disconnected_failed_tasks.rb confirm"
  exit
end

puts ""
puts "===== 开始执行 ====="

rows.each do |model, scope, uuids, count|
  next if count.zero?

  # 先释放归属快照（只标记 released_at、不删记录，供迟到的回调认领账号/浏览器）
  TaskAssignment.release_many!(uuids, '远端机器断开，重置待重新分配')

  attrs = {
    status:      model.statuses['pending'],
    account_id:  nil,
    browser_id:  nil,
    start_at:    nil,
    error_msg:   nil,
    failure_count: 0,
    updated_at:  Time.current
  }
  updated = scope.update_all(attrs)
  puts format('  %-20s 已重置 %d 条 → pending（failure_count 清零）', model.name, updated)
end

puts ""
puts "===== 完成 ====="
puts "已重置 #{total} 条因远端断开失败的任务，它们会重新进入资源分配队列。"
