# 检查指定 KOL / 联系方式是否已收到对方回复（自动识别发起账号，走浏览器通道）
#
# 与 recheck_934_replies.rb 的区别：不写死 934，而是用每个联系方式的
# 「最后发送成功账号」（last_outgoing_account）来查回复，适合定向排查单个 KOL。
#
# 查回复是异步的：脚本只负责下发，机器端执行完会回调 apply_reply_result
# 自动入库并转「待回复」；结果可看触达日志页 / KOL 状态。
#
# 用法：
#   按 KOL（自动挑该 KOL 处于「联系中/未回复」的 twitter 联系方式）：
#     bundle exec rails runner scripts/check_kol_reply.rb IDS=494
#   按联系方式（精确指定，不限状态）：
#     bundle exec rails runner scripts/check_kol_reply.rb CONTACTS=1215
#   真正下发（默认只预览）：
#     EXEC=1 bundle exec rails runner scripts/check_kol_reply.rb IDS=494

# 参数既支持环境变量（IDS=494 bundle exec ...）也支持命令行尾参（... IDS=494）
def param(name)
  v = ENV[name]
  return v if v.present?
  arg = ARGV.find { |a| a.start_with?("#{name}=") }
  arg && arg.split('=', 2)[1]
end

PHASE_EXEC = param('EXEC') == '1'

kol_ids     = param('IDS').to_s.split(/[,\s]+/).map(&:to_i).reject(&:zero?).uniq
contact_ids = param('CONTACTS').to_s.split(/[,\s]+/).map(&:to_i).reject(&:zero?).uniq

if contact_ids.empty? && kol_ids.empty?
  puts "请指定 IDS=KOL_id 或 CONTACTS=contact_id"
  exit 1
end

if contact_ids.any?
  contacts = KolContact.where(id: contact_ids, platform: KolContact.platforms[:twitter]).includes(:kol).to_a
else
  statuses = [KolContact.statuses[:contacting], KolContact.statuses[:unresponsive]]
  contacts = KolContact.where(kol_id: kol_ids, platform: KolContact.platforms[:twitter], status: statuses).includes(:kol).to_a
end

puts "待检查联系方式 #{contacts.size} 个"

pairs = []
contacts.each do |c|
  account = c.last_outgoing_account
  if account.nil?
    puts "  [跳过] contact##{c.id}（KOL##{c.kol_id}）无成功发送记录"
    next
  end
  unless KolAccountAllocator.reply_check_via_browser?(account)
    puts "  [跳过] contact##{c.id}（KOL##{c.kol_id}）账号##{account.id} 无可用浏览器"
    next
  end
  pairs << [c, account]
end

puts "可下发查回复 #{pairs.size} 个"
puts '-' * 60
pairs.each do |c, a|
  puts "  contact##{c.id}  KOL##{c.kol_id} #{c.kol&.name}  [contact=#{c.status}]  账号##{a.id} #{a.account_name}"
end
puts '-' * 60

unless PHASE_EXEC
  puts "以上为预览，未下发请求。加 EXEC=1 实际触发："
  puts "  EXEC=1 bundle exec rails runner scripts/check_kol_reply.rb CONTACTS=1215"
  exit
end
exit if pairs.empty?

triggered = failed = 0
pairs.each do |c, a|
  result = KolOutreachApi.check_reply(platform: c.platform, account: a, contact: c)
  if result[:async]
    triggered += 1
    puts "[已触发] contact##{c.id}（KOL##{c.kol_id}）task=#{result[:task_id]}"
  else
    failed += 1
    puts "[失败] contact##{c.id}：#{result[:error].presence || '机器端未受理'}"
  end
rescue => e
  failed += 1
  puts "[异常] contact##{c.id}：#{e.message}"
end

puts '=' * 60
puts "触发完成：成功 #{triggered}，失败 #{failed}"
puts "有回复会由机器端回调自动入库并转「待回复」；结果可看触达日志页。"
