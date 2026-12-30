# 释放因「TW_MSG2 打开发送入口失败」被误判「无法联系」的 KOL
#
# 背景：浏览器发私信时机器端返回 TW_MSG2（打开发送入口失败：Passcode 输入后未跳转回私信主页，
#   密码可能错误或界面异常）。这是服务端/页面问题，不是「对方不接收私信」。
#   但旧的二分类逻辑把「非账号异常」的失败兜底判成「对方无法私信」并停用联系方式，导致误报。
#
# 用法：
#   预览（只统计，不改数据）：
#     bundle exec rails runner scripts/release_tw_msg2_kols.rb
#   执行恢复：
#     bundle exec rails runner scripts/release_tw_msg2_kols.rb confirm

MATCH_PREFIX = 'TW_MSG2 打开发送入口失败'

confirm = ARGV.include?('confirm')

msgs = KolMessage.where(direction: :outgoing, status: :sent_failed)
                .where("error_msg LIKE ?", "%#{MATCH_PREFIX}%")
                .where.not(kol_contact_id: nil)

contact_ids = msgs.pluck(:kol_contact_id).uniq
contacts = KolContact.where(id: contact_ids, status: :disabled).includes(:kol)

puts "=== 命中「#{MATCH_PREFIX}」且联系方式被停用 ==="
puts "失败消息 #{msgs.size} 条，涉及被停用联系方式 #{contacts.size} 个"
puts

if contacts.empty?
  puts "（无需要恢复的联系方式）"
else
  contacts.each do |c|
    k = c.kol
    puts "  contact##{c.id}  KOL##{k&.id}  #{k&.name}  #{c.platform}/#{c.nickname.presence || c.url}  [KOL状态=#{k&.status}]"
  end
end

if confirm
  restored = 0
  requeued = 0
  contacts.each do |c|
    c.update!(status: :active, monitor_until: nil, next_poll_at: nil)
    restored += 1
    k = c.kol
    next if k.nil?
    if %w[unreachable unresponsive].include?(k.status.to_s) && k.enqueue!
      requeued += 1
    end
  end
  puts "\n完成：恢复联系方式 #{restored} 个，重新入队 KOL #{requeued} 个"
else
  puts "\n以上为预览，未改动任何数据。"
  puts "执行恢复：bundle exec rails runner scripts/release_tw_msg2_kols.rb confirm"
end
