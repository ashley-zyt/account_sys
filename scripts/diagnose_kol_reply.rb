# 诊断 KOL 查回复链路：定位「对方回复了但系统没获取到」的原因
# 用法：bundle exec rails runner scripts/diagnose_kol_reply.rb [kol_id]
#   不带 kol_id：输出全局统计；带 kol_id：只看该 KOL 的联系方式明细

now = Time.current
puts "=== 查回复机制概览 ==="
puts "监测窗口 reply_monitor_days = #{KolScheduler.reply_monitor_days} 天"
puts "轮询调度：每 6 小时 KolReplyPoller.run（next_poll 衰减 12h/24h/72h）"

scope = KolContact.where(status: KolContact.statuses[:contacting])
scope = scope.where(kol_id: ARGV[0].to_i) if ARGV[0].present?

puts "\n=== contacting 联系方式：#{scope.count} 个 ==="
puts "监测已过期（monitor_until 已过，不会再查）：#{scope.where('monitor_until <= ?', now).count}"
puts "监测中（14 天内）：#{scope.where('monitor_until > ?', now).count}"
puts "无 monitor_until：#{scope.where(monitor_until: nil).count}"

active = scope.where('monitor_until > ?', now)
puts "\n监测中但 next_poll 未到期（要等）：#{active.where('next_poll_at > ?', now).count}"
puts "监测中且 next_poll 已到期（本轮会查）：#{active.where('next_poll_at IS NULL OR next_poll_at <= ?', now).count}"

# 逐个看明细（尤其是指定某个 KOL 时）
list = scope.order(:kol_id).includes(:kol)
list.each do |c|
  exp = c.monitor_until && c.monitor_until <= now ? '【监测过期】' : ''
  next_poll = c.next_poll_at.nil? ? '立即' : (c.next_poll_at <= now ? '已到期' : c.next_poll_at.strftime('%m-%d %H:%M'))
  acct = c.last_outgoing_account
  puts "  contact##{c.id} KOL##{c.kol_id} #{c.kol&.name} platform=#{c.platform} " \
       "监测截止=#{c.monitor_until&.strftime('%m-%d %H:%M')} next_poll=#{next_poll} " \
       "上次发送账号=#{acct ? "##{acct.id}(#{acct.id == 934 ? '934-API' : '浏览器'})" : '无'} #{exp}"
end

puts "\n提示："
puts "  - 【监测过期】的 contact：14 天窗口已过，系统已停止查回复（对方此时才回复会漏）。"
puts "  - next_poll 未到期的：还没轮到查，等 next_poll 时间到才会查。"
puts "  - 上次发送账号=无：该 contact 没有成功发送记录，查回复会被跳过。"
puts "  - 浏览器账号的查回复是异步的，可看 log/kol_reply_poller.log 和「异步任务」页确认机器端是否真的执行了查回复。"
