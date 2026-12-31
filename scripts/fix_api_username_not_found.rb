# 重置「X API 联系时 @username 无效/账号不存在」被误处理的 KOL 联系方式
#
# 背景：X API（934）发私信时，若对方 @username 解析不到 user_id（账号不存在），
#   历史逻辑只停用了联系方式（status=disabled），但：
#   - 没标记 dm_blocked_reason（账号不存在/@username 失效）
#   - 没把「已无其它可私信渠道」的 KOL 置为「无法联系」，导致 KOL 停在 pending 反复重试
#
# 本脚本把这类历史记录纠正：
#   - 联系方式 → disabled，dm_blocked_reason = username_not_found（账号不存在/@username 失效）
#   - KOL 若无其它可私信联系方式 → unreachable（无法联系）；否则清等待时间让其尽快换渠道
#
# 匹配：失败消息 error_msg 含「无法解析对方 X user_id」（区别于「账号 token 失效」这类我方问题）
#
# 用法：
#   预览： bundle exec rails runner scripts/fix_api_username_not_found.rb
#   执行： bundle exec rails runner scripts/fix_api_username_not_found.rb confirm

MATCH = "%无法解析对方 X user_id%"
confirm = ARGV.include?('confirm')

msgs = KolMessage.where(direction: :outgoing, status: :sent_failed)
                .where("error_msg LIKE ?", MATCH)
                .where.not(kol_contact_id: nil)

contact_ids = msgs.pluck(:kol_contact_id).uniq
contacts = KolContact.where(id: contact_ids).includes(:kol).to_a

puts "=== 命中「无法解析对方 X user_id」的失败消息 ==="
puts "失败消息 #{msgs.size} 条，涉及联系方式 #{contacts.size} 个"
puts

if contacts.empty?
  puts "（无需要重置的联系方式）"
  exit
end

contacts.each do |c|
  k = c.kol
  other_usable = k ? k.kol_contacts.where.not(id: c.id).any? { |oc| oc.outreach_usable? } : false
  puts "  contact##{c.id}  KOL##{k&.id}  #{k&.name}  #{c.platform}/#{c.nickname.presence || c.url}  [contact=#{c.status} KOL=#{k&.status} 其它可联系=#{other_usable}]"
end

exit unless confirm

disabled = requeued = unreachable = 0
contacts.each do |c|
  c.update!(status: :disabled, dm_blocked_reason: :username_not_found, monitor_until: nil, next_poll_at: nil)
  disabled += 1

  k = c.kol
  next if k.nil?
  # 只处理仍处于自动触达流程中的 KOL；人工终态（洽谈中/已合作/已拒绝/未回复/无法联系）不动
  next unless %w[pending contacting].include?(k.status.to_s)

  if k.has_outreachable_contacts?
    k.update!(status: :pending, next_action_at: nil)
    requeued += 1
  else
    k.update!(status: :unreachable, next_action_at: nil)
    unreachable += 1
  end
end

puts "\n完成：停用联系方式 #{disabled} 个；KOL 置无法联系 #{unreachable} 个，重排队 #{requeued} 个"
