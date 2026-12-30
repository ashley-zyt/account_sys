# 诊断 X API 查回复链路：定位「对方回复了但没查到」的原因
# 用法：bundle exec rails runner scripts/diagnose_fetch_replies.rb <kol_contact_id>

contact = KolContact.find_by(id: ARGV[0].to_i)
abort "找不到 contact id=#{ARGV[0]}" unless contact

account = contact.last_outgoing_account
puts "contact##{contact.id} KOL##{contact.kol_id} platform=#{contact.platform}"
puts "last_outgoing_account=#{account&.id} (#{account&.id == 934 ? '934-API' : '浏览器'})"
puts "x_user_id 缓存=#{contact.x_user_id.inspect}"
puts "url=#{contact.url.inspect}"

if account.nil?
  puts "无发送账号，查回复会被跳过"
  exit
end

# 1. token
token = XAuthService.access_token_for(account)
puts "\n[1] access_token = #{token.present? ? "有(长度 #{token.length})" : '无（token 失效，会静默返回无回复）'}"

# 2. participant_id（解析对方 X user_id）
pid, err = KolXOutreach.send(:resolve_participant_id, account, contact)
puts "[2] participant_id = #{pid.inspect}  error=#{err.inspect}"

# 3. dm_events 原始返回
if token.present? && pid.present?
  resp = XApi.dm_events(access_token: token, participant_id: pid, max_results: 100)
  ok = XApi.success?(resp)
  puts "[3] dm_events code=#{resp[:code]} success=#{ok}"
  body = resp[:body]
  puts "    body 类型=#{body.class}"
  if body.is_a?(Hash)
    puts "    body keys=#{body.keys.inspect}"
    data = body['data']
    puts "    data 条数=#{Array(data).size}"
    Array(data).first(20).each do |ev|
      puts "    - event_type=#{ev['event_type'].inspect} sender_id=#{ev['sender_id'].inspect} created_at=#{ev['created_at'].inspect} text=#{ev['text'].to_s.truncate(40).inspect}"
    end
  end
end

puts "\n说明："
puts "  [1] 无 token → 934 的 X 授权失效，需重新授权"
puts "  [2] participant_id 为 nil → @username 解析失败（x_user_id 没缓存且查不到）"
puts "  [3] 有 data 但 event_type/sender_id 字段不对 → filter_map 过滤逻辑和真实返回字段不匹配，对方回复被漏掉"
