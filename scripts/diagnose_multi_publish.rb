# frozen_string_literal: true
# ============================================================
# 诊断：某账号为什么一天被分配并发布多次任务
# ============================================================
# 只读脚本，不修改数据。从「账号 → 任务 → 归属快照 → 发布日志 → 每日对账」多角度
# 还原该账号近 N 天的分配与发布次数，定位「一天多次」的根因（分配闸门失效 / 时区错位 / 回写漏字段）。
#
# 用法：
#   bundle exec rails runner scripts/diagnose_multi_publish.rb <account_id> [回溯天数]
#   例：bundle exec rails runner scripts/diagnose_multi_publish.rb 123 7
# ============================================================

account_id = ARGV[0]
days = (ARGV[1] || 7).to_i

account = Account.find_by(id: account_id)
abort "账号不存在: #{account_id}" unless account

puts "=" * 72
puts "账号一天多次发布诊断"
puts "=" * 72
puts "账号: #{account.account_name} (##{account.id})"
puts "状态: #{account.status}"
puts "工作模式: #{account.work_type} | 主题: #{account.theme} | 平台: #{account.platform}"
puts "浏览器: #{account.browser&.profile_name || '无'} (machine_host=#{account.browser&.machine_host || '无'})"
puts ""
puts "【时区】Time.zone=#{Time.zone}  Time.current=#{Time.current}"
puts "        Date.today=#{Date.today}  Date.current=#{Date.current}"
puts "        Time.current.utc_offset=#{Time.current.utc_offset}（28800=北京时间+8）"
if Date.today != Date.current
  puts "        ⚠️ Date.today != Date.current：服务器系统时区 ≠ Beijing，可能引发 has_posted_today 误判"
end
puts ""

task_model = account.task_model_for_work_type
abort "该账号 work_type=#{account.work_type} 无对应资源队列模型，无法诊断" unless task_model
puts "资源队列模型: #{task_model.name}"
puts ""

# ---------- 1. 任务状态分布 ----------
puts "【1】#{task_model.name} 中该账号的任务状态分布（全量）"
dist = task_model.where(account_id: account.id).group(:status).count
if dist.empty?
  puts "  （该账号在此队列没有任何任务）"
else
  dist.sort_by { |s, _| s.to_s }.each { |s, n| puts "  #{s}=#{n}" }
end
puts ""

# ---------- 2. 成功任务明细 ----------
since = days.days.ago
success_tasks = task_model.where(account_id: account.id, status: :success)
                          .order(actual_publish_time: :desc)
                          .limit(200)
puts "【2】成功任务（按 actual_publish_time 倒序，最多 200 条，含空发布时间）"
if success_tasks.empty?
  puts "  （无 success 任务）"
else
  puts "  #{'id'.rjust(6)} #{'theme'.ljust(12)} #{'platform'.ljust(10)} #{'created_at'.ljust(16)} #{'start_at'.ljust(16)} #{'actual_publish_time'.ljust(16)} fail uuid"
  success_tasks.each do |t|
    created = t.created_at&.strftime('%m-%d %H:%M').to_s
    started = t.start_at&.strftime('%m-%d %H:%M').to_s
    apt     = t.actual_publish_time&.strftime('%m-%d %H:%M').to_s
    fc      = t.respond_to?(:failure_count) ? t.failure_count.to_i : 0
    puts "  #{t.id.to_s.rjust(6)} #{t.theme.to_s.ljust(12)} #{t.platform.to_s.ljust(10)} #{created.ljust(16)} #{started.ljust(16)} #{apt.ljust(16)} #{fc.to_s.rjust(4)} #{t.task_uuid}"
  end
end
puts ""

# ---------- 3. 成功任务按「实际发布时间」日期分组 ----------
puts "【3】成功任务按 actual_publish_time 的日期分组（⚠️ 一天多条 = 真发多次）"
grouped = success_tasks.group_by { |t| t.actual_publish_time ? t.actual_publish_time.to_date : nil }
if grouped.empty?
  puts "  （无）"
else
  grouped.sort_by { |d, _| d || Date.new(0) }.each do |d, list|
    label = d ? d.to_s : 'actual_publish_time 为空'
    flag = list.size > 1 ? "  ⚠️ 一天 #{list.size} 条 success" : ""
    puts "  #{label}：#{list.size} 条#{flag}"
  end
end
puts ""

# ---------- 4. actual_publish_time 为空 ----------
null_apt = task_model.where(account_id: account.id, status: :success, actual_publish_time: nil).count
puts "【4】success 但 actual_publish_time 为空的条数（空会导致 has_posted_today 失效→重复分配）：#{null_apt}"
puts ""

# ---------- 5. 归属快照（分配了几次） ----------
puts "【5】归属快照 TaskAssignment（该账号被发活的次数，近 #{days} 天）"
assigns = TaskAssignment.where(account_id: account.id).where('assigned_at >= ?', since).order(assigned_at: :asc)
if assigns.empty?
  puts "  （无）"
else
  assigns.each do |a|
    rel = a.released_at ? "释放于 #{a.released_at.strftime('%m-%d %H:%M')}" : "未释放"
    puts "  ##{a.id} task_uuid=#{a.task_uuid} 发活=#{a.assigned_at&.strftime('%m-%d %H:%M')} #{rel} reason=#{a.release_reason.to_s.truncate(30)}"
  end
end
puts ""

# ---------- 6. 发布日志 ----------
puts "【6】发布日志 TaskLog（近 #{days} 天）"
logs = TaskLog.where(account_id: account.id).where('run_at >= ?', since).order(run_at: :asc)
if logs.empty?
  puts "  （无）"
else
  puts "  #{'run_at'.ljust(16)} #{'status'.ljust(8)} #{'channel'.ljust(10)} task_uuid"
  logs.each do |l|
    puts "  #{l.run_at&.strftime('%m-%d %H:%M').to_s.ljust(16)} #{l.status.to_s.ljust(8)} #{l.publish_channel.to_s.ljust(10)} #{l.task_uuid}"
  end
  puts ""
  puts "  按日期统计 success 日志条数："
  success_logs = logs.select { |l| l.status.to_s == 'success' }
  if success_logs.empty?
    puts "    （无 success 日志）"
  else
    success_logs.group_by { |l| l.run_at.to_date }.sort.each do |d, list|
      flag = list.size > 1 ? "  ⚠️ 一天 #{list.size} 条 success" : ""
      puts "    #{d}：#{list.size} 条#{flag}"
    end
  end
end
puts ""

# ---------- 7. 每日对账 ----------
puts "【7】每日对账 AccountPublishDaily（近 #{days} 天）"
dailies = AccountPublishDaily.where(account_id: account.id).where('stat_date >= ?', Date.today - days).order(stat_date: :asc)
if dailies.empty?
  puts "  （无）"
else
  dailies.each do |d|
    puts "  #{d.stat_date} result=#{d.result} reason=#{d.reason.to_s.truncate(30)} task_log_id=#{d.task_log_id}"
  end
end

puts ""
puts "=" * 72
puts "诊断完成。"
puts "=" * 72
