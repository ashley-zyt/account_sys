# -*- coding: utf-8 -*-
# Reddit 全量重新检测（遍历所有已建立的 Reddit 账号）
#
# 遍历 reddit_nurture_states 里所有启用中的账号，逐个异步下发检测，
# 结果由机器端完成后回调 browser_tasks/result 回写。用于批量刷新所有 Reddit 账号的最新状态。
# 可在后台「异步任务」页查看每个检测的进度。
#
# 用法：
#   bundle exec rails runner scripts/reddit_nurture_all.rb

states = RedditNurtureState.where(enabled: true).includes(:browser).order(:id).to_a

if states.empty?
  puts "暂无 Reddit 养号账号（首次运行前，可先用脚本遍历浏览器自动建立）"
  exit 0
end

puts "===== Reddit 全量重新检测（#{states.size} 个）====="
puts ""

success = 0
fail    = 0

states.each_with_index do |s, i|
  ok = RedditNurtureScheduler.dispatch(s)

  puts format("[%2d/%d] %-24s → %s", i + 1, states.size, s.profile_name, ok ? '已下发（异步）' : '下发失败')
  ok ? success += 1 : fail += 1
end

puts ""
puts "已下发 #{success} 个，失败 #{fail} 个。"
puts "结果由机器端完成后回调回写，可在后台「异步任务」页查看进度与状态。"
