# -*- coding: utf-8 -*-
# Reddit 养号（账号状态检测）独立脚本
#
# 用法：
#   bundle exec rails runner scripts/reddit_nurture.rb <profile_name> [--async]
#
#   例（同步，等机器端执行完返回 status/info）：
#     bundle exec rails runner scripts/reddit_nurture.rb reddit_account_01
#
#   例（异步，立即返回 accepted + task_id，结果稍后回调 browser_tasks/result）：
#     bundle exec rails runner scripts/reddit_nurture.rb reddit_account_01 --async
#
# 说明：
#   - 直接传入浏览器 profile_name（Undetectable profile 名），
#     域名自动取系统里该浏览器标注的机器域名（browser.machine_host）。
#   - Reddit 只需 profile_name + platform（固定 reddit），其余（host/port/wait_seconds 等）走机器端默认。
#   - 请求走 RemoteApiClient（自动带 X-API-Key 鉴权头，与系统内其它机器端调用一致）。

profile_name = ARGV[0]
async = ARGV.include?('--async')

if profile_name.blank?
  puts "用法: bundle exec rails runner scripts/reddit_nurture.rb <profile_name> [--async]"
  puts "示例: bundle exec rails runner scripts/reddit_nurture.rb reddit_account_01"
  exit 1
end

browser = Browser.find_by(profile_name: profile_name)
if browser.nil?
  puts "❌ 找不到浏览器 profile_name=#{profile_name}"
  exit 1
end

machine_host = browser.machine_host
if machine_host.blank?
  puts "❌ 浏览器 #{profile_name} 未设置运营机器域名（machine_host），无法调用"
  exit 1
end

endpoint = "https://#{machine_host}/accounts/nurture"
request_data = {
  profile_name: browser.profile_name,
  platform: 'reddit'
}
request_data[:async] = true if async

puts "===== Reddit 养号（账号状态检测）====="
puts "浏览器: #{browser.profile_name}"
puts "机器域名: #{machine_host}"
puts "模式: #{async ? '异步' : '同步'}"
puts "请求: POST #{endpoint}"
puts "payload: #{request_data.inspect}"
puts ""

begin
  # 同步养号机器端要等养号完成才返回（wait_seconds 默认 45s），超时给足
  response = RemoteApiClient.post(endpoint, request_data, read_timeout: 420)
  body = JSON.parse(response.body)

  if async
    if body['type'] == 'accepted'
      puts "✅ 已受理（异步）task_id=#{body['task_id']}"
      puts "   结果稍后由机器端回调 /api/v1/browser_tasks/result"
    else
      puts "⚠️ 未返回 accepted：#{body.inspect}"
    end
  else
    puts "状态: #{body['status']}"
    puts "信息: #{body['info']}"
  end
rescue Net::ReadTimeout
  puts "❌ 请求超时（同步养号耗时较长，请重试或改用 --async）"
  exit 1
rescue JSON::ParserError
  puts "❌ 响应解析失败: #{response.body}"
  exit 1
rescue => e
  puts "❌ 请求异常: #{e.class} #{e.message}"
  exit 1
end
