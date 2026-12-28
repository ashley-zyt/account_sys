# 指定一批账号，批量采集发文数据（调用机器端 /accounts/fetch_posts，async 下发）。
#
# 用法：
#   1) 指定 account_id 列表（空格分隔）：
#      bundle exec rails runner scripts/fetch_posts_batch.rb 12 34 56
#   2) 按主题筛选：
#      bundle exec rails runner scripts/fetch_posts_batch.rb --theme "主题名"
#   3) 按平台筛选（facebook/twitter/tiktok/youtube/instagram）：
#      bundle exec rails runner scripts/fetch_posts_batch.rb --platform twitter
#   4) 从文件读 account_id（每行一个）：
#      bundle exec rails runner scripts/fetch_posts_batch.rb --file /tmp/ids.txt
#
# 说明：
#   - 逐账号异步下发（机器端排队执行，完成后数据经 /api/v1/post_stats 回传落库）。
#   - 账号需绑定浏览器，且浏览器设置了 machine_host（域名），否则下发失败。

require 'optparse'

options = {}
ids = []

OptionParser.new do |o|
  o.on('--theme T')    { |v| options[:theme] = v }
  o.on('--platform P') { |v| options[:platform] = v }
  o.on('--file F')     { |v| options[:file] = v }
end.parse!(ARGV)

ids = ARGV.map { |s| s.to_i }.reject(&:zero?)

scope = Account.all
if options[:file]
  file_ids = File.read(options[:file]).lines.map(&:strip).reject(&:empty?).map(&:to_i)
  scope = scope.where(id: file_ids)
elsif ids.any?
  scope = scope.where(id: ids)
elsif options[:theme].present?
  scope = scope.where(theme: options[:theme])
elsif options[:platform].present?
  scope = scope.where(platform: options[:platform])
else
  abort "请提供账号范围：account_id 列表 / --theme / --platform / --file"
end

accounts = scope.order(:id).to_a
abort "未找到任何账号" if accounts.empty?

puts "开始批量采集 #{accounts.size} 个账号（发文数据）..."
success = 0
failed_ids = []

accounts.each_with_index do |a, i|
  result = Util.fetch_account_post_data(account_id: a.id)
  if result[:success]
    success += 1
    puts "[#{i + 1}/#{accounts.size}] ✓ #{a.account_name}(##{a.id}) 下发成功"
  else
    failed_ids << a.id
    puts "[#{i + 1}/#{accounts.size}] ✗ #{a.account_name}(##{a.id}) 下发失败: #{result[:message]}"
  end
  sleep 2 if i < accounts.size - 1
end

puts "完成：成功 #{success}，失败 #{accounts.size - success}"
puts "失败账号 ID：#{failed_ids.join(', ')}" if failed_ids.any?
