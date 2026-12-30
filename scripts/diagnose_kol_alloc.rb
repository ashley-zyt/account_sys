# 诊断「缺少内部账号」：排查 twitter 各账号是否达每日上限 / 休眠 / 未绑浏览器
#
# 用法： bundle exec rails runner scripts/diagnose_kol_alloc.rb

def today_count(account)
  KolMessage.where(
    account_id: account.id,
    direction: KolMessage.directions[:outgoing],
    status: [KolMessage.statuses[:queued], KolMessage.statuses[:sent_success], KolMessage.statuses[:sent_failed]],
    created_at: Time.current.beginning_of_day..Time.current.end_of_day
  ).count
end

max_per_day = KolAccountAllocator.max_contacts_per_day
puts "max_contacts_per_day = #{max_per_day}"
puts

pinned = Account.find_by(id: KolAccountAllocator::TWITTER_PINNED_ACCOUNT_ID)
puts "=== 934（API 账号）==="
if pinned
  authorized = pinned.x_credential&.authorized?
  sleeping = pinned.kol_sleeping?
  n = today_count(pinned)
  puts "  授权=#{authorized}  休眠=#{sleeping}  今日尝试=#{n}#{n >= max_per_day ? '  ←已达上限' : ''}"
else
  puts "  不存在"
end
puts

accounts = Account.active.where(platform: 'twitter').where.not(id: KolAccountAllocator::TWITTER_PINNED_ACCOUNT_ID).includes(:browser)
puts "=== 浏览器 twitter 账号（#{accounts.size} 个）==="
accounts.each do |a|
  b = a.browser
  bound = b&.machine_host.present?
  cloud = b&.cloud_phone?
  n = today_count(a)
  flags = []
  flags << '未绑浏览器' unless bound
  flags << '云手机' if cloud
  flags << '休眠' if a.kol_sleeping?
  flags << '达上限' if n >= max_per_day
  puts "  id=#{a.id}  theme=#{a.theme}  绑浏览器=#{bound}  云手机=#{cloud}  今日尝试=#{n}  #{flags.join(',')}"
end
