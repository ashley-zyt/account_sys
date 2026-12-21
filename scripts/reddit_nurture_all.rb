# -*- coding: utf-8 -*-
# Reddit 初始状态检测（一次性全量，异步下发）
#
# 对所有「浏览器状态 = 正常」的浏览器（非云手机、已绑机器域名）逐个异步下发 Reddit 状态检测，
# 每个返回 accepted 即登记 BrowserTaskRecord，结果由机器端完成后回调 browser_tasks/result 回写。
# 可在后台「异步任务」页查看每个检测的进度。
#
# 用法：
#   bundle exec rails runner scripts/reddit_nurture_all.rb

browsers = Browser.正常
                  .joins(:machine)
                  .where.not("browsers.profile_name LIKE ?", "%云手机%")
                  .where.not(machines: { host: [nil, ""] })
                  .order(:id)
                  .to_a

if browsers.empty?
  puts "没有可检测的浏览器（状态=正常 且已绑机器域名、非云手机）"
  exit 0
end

puts "===== Reddit 初始状态检测（全量异步下发 #{browsers.size} 个）====="
puts ""

success = 0
fail    = 0

browsers.each_with_index do |b, i|
  state = RedditNurtureState.find_or_create_by!(browser_id: b.id) do |s|
    s.profile_name = b.profile_name
  end

  ok = RedditNurtureScheduler.dispatch(state)

  puts format("[%2d/%d] %-24s → %s", i + 1, browsers.size, b.profile_name, ok ? '已下发（异步）' : '下发失败')
  ok ? success += 1 : fail += 1
end

puts ""
puts "已下发 #{success} 个，失败 #{fail} 个。"
puts "结果由机器端完成后回调回写，可在后台「异步任务」页查看进度与状态。"
