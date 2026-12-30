# 用 conversation_id 查 DM 事件，验证对方回复是否在这个会话里。
# 用法：bundle exec rails runner scripts/diagnose_conv_events.rb
require 'net/http'
require 'json'

acct = Account.find(934)
token = XAuthService.access_token_for(acct)
self_id = acct.x_credential&.x_user_id.to_s
conv_id = "1527901666003013632-2101516049212686336"
puts "conversation_id = #{conv_id}"
puts "self_id = #{self_id}"

uri = URI("https://api.twitter.com/2/dm_conversations/#{conv_id}/dm_events?max_results=100&dm_event.fields=id,text,event_type,dm_conversation_id,created_at,sender_id")
req = Net::HTTP::Get.new(uri)
req['Authorization'] = "Bearer #{token}"
resp = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |h| h.request(req) }

puts "code=#{resp.code}"
body = JSON.parse(resp.body.to_s)
puts "meta=#{body['meta'].inspect}"
data = Array(body['data'])
puts "data 条数=#{data.size}"
data.each do |ev|
  tag = ev['sender_id'].to_s == self_id ? '[我方]' : '[对方]'
  puts "  #{tag} sender=#{ev['sender_id']} at=#{ev['created_at']} text=#{ev['text'].to_s.truncate(60)}"
end
