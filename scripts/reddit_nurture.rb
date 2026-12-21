# -*- coding: utf-8 -*-
# Reddit 养号/状态检测 —— 单账号脚本（异步，与系统调度一致）
#
# 用法：
#   bundle exec rails runner scripts/reddit_nurture.rb <profile_name>
#
#   例：
#     bundle exec rails runner scripts/reddit_nurture.rb reddit_account_01
#
# 说明：
#   - 直接传入浏览器 profile_name，域名自动取系统里该浏览器标注的机器域名；
#   - 异步下发（async: true），下发成功即登记 BrowserTaskRecord，可在「异步任务」页查进度，
#     结果由机器端完成后回调 /api/v1/browser_tasks/result 回写到 reddit_nurture_states / _logs。

profile_name = ARGV[0]
if profile_name.blank?
  puts "用法: bundle exec rails runner scripts/reddit_nurture.rb <profile_name>"
  puts "示例: bundle exec rails runner scripts/reddit_nurture.rb reddit_account_01"
  exit 1
end

browser = Browser.find_by(profile_name: profile_name)
if browser.nil?
  puts "❌ 找不到浏览器 profile_name=#{profile_name}"
  exit 1
end

state = RedditNurtureState.find_or_create_by!(browser_id: browser.id) do |s|
  s.profile_name = browser.profile_name
end

puts "===== Reddit 养号（异步检测）====="
puts "浏览器: #{browser.profile_name}"
puts "机器域名: #{browser.machine_host || '（未设置）'}"
puts ""

ok = RedditNurtureScheduler.dispatch(state)
puts ok ? "✅ 已异步下发，结果稍后回调回写（可在「异步任务」页查进度）" : "❌ 下发失败，请查看日志 log/reddit_nurture.log"
