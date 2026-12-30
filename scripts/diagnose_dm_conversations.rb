# 诊断：列出 934 的所有 DM 会话，找出「对方发来的消息」，定位对方回复所在会话。
# 用法：bundle exec rails runner scripts/diagnose_dm_conversations.rb
require 'net/http'
require 'json'

acct = Account.find(934)
token = XAuthService.access_token_for(acct)
self_id = acct.x_credential&.x_user_id.to_s
puts "self_id(934) = #{self_id.inspect}"

def get_json(url, token)
  uri = URI(url)
  req = Net::HTTP::Get.new(uri)
  req['Authorization'] = "Bearer #{token}"
  resp = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |h| h.request(req) }
  { code: resp.code.to_i, body: resp.body.to_s }
rescue => e
  { code: -1, body: e.message }
end

r = get_json("https://api.twitter.com/2/dm_conversations?max_results=100", token)
puts "\n[1] 会话列表 code=#{r[:code]}"
if r[:code] != 200
  puts "    原始返回: #{r[:body].to_s[0, 500]}"
else
  data = JSON.parse(r[:body])['data'].to_a
  puts "    会话数 = #{data.size}"
  found = 0
  data.each do |c|
    cid = c['id']
    er = get_json("https://api.twitter.com/2/dm_conversations/#{cid}/dm_events?max_results=100&dm_event.fields=id,text,event_type,created_at,sender_id", token)
    next unless er[:code] == 200
    events = JSON.parse(er[:body])['data'].to_a
    events.each do |ev|
      next if ev['sender_id'].to_s == self_id
      found += 1
      puts "  [对方回复] conv=#{cid} sender=#{ev['sender_id']} at=#{ev['created_at']} text=#{ev['text'].to_s.truncate(60)}"
    end
  end
  puts "    共找到对方回复 #{found} 条"
end
