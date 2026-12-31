# 补查「曾用 934（X API 固定账号）发私信」的 twitter 会话是否收到回复。
#
# 背景：X 私信已升级为端到端加密，旧接口 dm_events 读不到加密会话（返回空、不报错），
#       导致 934 联系过的 KOL 对方回复被漏检，部分被误判为「未回复」。
#       本脚本改用浏览器通道（读真实 X 页面）逐条补查。
#
# 有回复 → 机器端回调自动 apply_reply_result：contact→已回复、KOL→待回复；
# 无回复 → 保持原状，不做任何改动。
#
# 用法：
#   预览：     bundle exec rails runner scripts/recheck_934_replies.rb
#   触发：     EXEC=1 bundle exec rails runner scripts/recheck_934_replies.rb
#   指定 KOL： IDS=1,2,3 bundle exec rails runner scripts/recheck_934_replies.rb

PINNED_ID  = KolAccountAllocator::TWITTER_PINNED_ACCOUNT_ID

# 参数既支持环境变量（IDS=494 bundle exec ...）也支持命令行尾参（... IDS=494）
def param(name)
  v = ENV[name]
  return v if v.present?
  arg = ARGV.find { |a| a.start_with?("#{name}=") }
  arg && arg.split('=', 2)[1]
end

PHASE_EXEC = param('EXEC') == '1'

raw_ids   = param('IDS').to_s
BATCH_IDS = raw_ids.split(/[,\s]+/).map(&:to_i).reject(&:zero?).uniq

# 1) 校验 934 是否绑定了可用浏览器（查回复已改为仅浏览器通道）
acct = Account.find_by(id: PINNED_ID)
if acct.nil?
  puts "账号 #{PINNED_ID}（X API 固定账号）不存在"
  exit 1
end
unless KolAccountAllocator.reply_check_via_browser?(acct)
  puts "账号 #{PINNED_ID} 未绑定可用浏览器，无法走浏览器查回复。"
  puts "请先给 #{PINNED_ID} 绑定一个登录了该 X 账号的指纹浏览器（后台：账号-绑定浏览器）。"
  exit 1
end
puts "账号 #{PINNED_ID} 已绑定浏览器：#{acct.browser.profile_name}（#{acct.browser.machine_host}）"

# 2) 收集目标：twitter + 等回复状态（联系中/未回复）+ 最后一次发送成功账号 = 934
statuses = [KolContact.statuses[:contacting], KolContact.statuses[:unresponsive]]
scope = KolContact.where(platform: KolContact.platforms[:twitter], status: statuses)
scope = scope.where(kol_id: BATCH_IDS) if BATCH_IDS.any?

targets = []
scope.includes(:kol).find_each do |c|
  targets << c if c.last_outgoing_account&.id == PINNED_ID
end

puts "目标会话（twitter + 等回复 + 最后用 #{PINNED_ID} 发送）：#{targets.size} 个"
if targets.empty?
  puts "没有需要补查的会话。"
  exit
end

by_status = targets.group_by(&:status).transform_values(&:size)
puts "  其中：联系中 #{by_status['contacting'] || 0} 个，未回复 #{by_status['unresponsive'] || 0} 个"

puts '-' * 60
targets.each do |c|
  puts "  KOL##{c.kol_id} #{c.kol.name}（contact##{c.id}，状态=#{c.status}）"
end
puts '-' * 60

unless PHASE_EXEC
  puts "以上为预览，未下发请求。加 EXEC=1 实际触发。"
  exit
end

triggered = failed = 0
targets.each do |c|
  result = KolOutreachApi.check_reply(platform: c.platform, account: acct, contact: c)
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
puts "有回复的会话会由机器端回调自动入库并转「待回复」；无回复保持原状。"
