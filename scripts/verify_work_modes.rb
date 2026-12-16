# ============================================================
# 工作模式统一注册表 改造后验证脚本（只读，不修改任何数据）
#
# 用法：
#   bundle exec rails runner scripts/verify_work_modes.rb
#
# 输出：[OK] 全部通过即代表改造行为与改造前等价；
#        [FAIL] 表示该处映射与预期不一致，需排查。
# ============================================================

def ok(label, cond, detail = nil)
  mark = cond ? "[OK]  " : "[FAIL]"
  line = "#{mark} #{label}"
  line += "  -> #{detail}" if detail
  puts line
end

def assert_set(label, actual, expected)
  a = actual.map(&:to_s).sort
  e = expected.map(&:to_s).sort
  ok(label, a == e, "实际=#{a.inspect} 期望=#{e.inspect}")
end

puts "===== 1. 枚举映射（应与预期 9 个值完全一致） ====="
expected_enum = {
  "搬运剪映" => 0, "coze" => 1, "剪映" => 2, "人工运营" => 3,
  "Grok" => 4, "Heygen" => 5, "花生" => 6, "Notebooklm" => 7, "agent" => 8, "搬运混剪" => 9,
  "外部资源" => 10, "纯搬运" => 11
}
ok("Account.work_types", Account.work_types == expected_enum, Account.work_types.inspect)

puts "\n===== 2. 注册表条目 ====="
WorkMode.all.each do |m|
  puts "  #{m.enum_value}  #{m.name.ljust(8)} model=#{m.task_model.to_s.ljust(16)} 简称=#{m.short_name.ljust(6)} assign=#{m.scheduler_assign} publish=#{m.publish} manual=#{m.manual_assign} low_stock=#{m.low_stock_track}"
end

puts "\n===== 3. 中文名 -> 任务模型 映射 ====="
{
  "搬运剪映" => "MoveTask", "剪映" => "JianyingTask", "人工运营" => "OperationTask",
  "Grok" => "GrokTask", "Heygen" => "HeygenTask", "花生" => "HuashengTask", "Notebooklm" => "NotebooklmTask",
  "搬运混剪" => "HunjianTask", "外部资源" => "ExternalPublishTask", "纯搬运" => "PureMoveTask"
}.each do |name, klass|
  m = WorkMode.all.find { |x| x.name == name }
  ok("#{name} -> #{klass}", m && m.task_model == klass)
end
ok("coze 无任务模型", WorkMode.all.find { |x| x.name == 'coze' }&.task_model.nil?)
ok("agent 无任务模型", WorkMode.all.find { |x| x.name == 'agent' }&.task_model.nil?)
ok("agent 不参与调度/发布/手动分配/低库存",
   WorkMode.all.find { |x| x.name == 'agent' }&.then { |m| !m.scheduler_assign && !m.publish && !m.manual_assign && !m.low_stock_track })
ok("agent 参与仪表盘账号矩阵", WorkMode.dashboard_track_modes.map(&:name).include?('agent'))

puts "\n===== 4. 各调用点集合 ====="
assert_set("自动分配 scheduler_assign", WorkMode.scheduler_assign_modes.map(&:name), %w[搬运剪映 剪映 花生 Notebooklm 人工运营 Grok 搬运混剪 外部资源 纯搬运])
assert_set("发布 publishable", WorkMode.publishable_modes.map(&:name), %w[搬运剪映 剪映 花生 Notebooklm 人工运营 Grok Heygen 搬运混剪 外部资源 纯搬运])
assert_set("手动分配 manual_assign", WorkMode.manual_assign_map.keys, %w[搬运剪映 人工运营 Grok Heygen 剪映 花生 搬运混剪 外部资源 纯搬运])
assert_set("低库存预警 low_stock", WorkMode.low_stock_track_modes.map(&:name), %w[搬运剪映 剪映 Grok 花生 搬运混剪 纯搬运 人工运营 Heygen Notebooklm 外部资源])

puts "\n===== 5. 关联动态生成 ====="
bt = TaskLog.reflect_on_all_associations(:belongs_to).map(&:name)
assert_set("TaskLog belongs_to", bt, %w[move_task jianying_task grok_task operation_task heygen_task huasheng_task notebooklm_task hunjian_task external_publish_task pure_move_task log_account log_browser])
am = Account.reflect_on_all_associations(:has_many).map(&:name).map(&:to_s)
missing = %w[move_tasks jianying_tasks operation_tasks grok_tasks heygen_tasks huasheng_tasks notebooklm_tasks hunjian_tasks external_publish_tasks pure_move_tasks] - am
ok("Account has_many 含全部资源队列(含 notebooklm)", missing.empty?, "缺失 #{missing.inspect}")

puts "\n===== 6. 发布调度 dry-run（只读，不执行发布） ====="
tasks = PublishScheduler.fetch_all_tasks
puts "  fetch_all_tasks 返回 #{tasks.size} 条 waiting_publish 任务"
tasks.first(3).each do |t|
  m = WorkMode.for_model(t.class)
  puts "  - #{t.class.name}##{t.id}  type_name=#{m&.type_name}  video_field=#{m&.video_field}"
end
sample = tasks.first
if sample
  puts "  build_request_data 字段: #{PublishScheduler.build_request_data(sample).keys.inspect}"
end

puts "\n===== 完成 ====="
