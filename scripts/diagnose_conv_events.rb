# 双向翻页查 DM 事件，把 next_token 和 previous_token 两个方向都翻全，
# 找出对方（sender != self）发来的消息。
# 用法：bundle exec rails runner scripts/diagnose_conv_events.rb
require 'net/http'
require 'json'

acct = Account.find(934)
token = XAuthService.access_token_for(acct)
self_id = acct.x_credential&.x_user_id.to_s
conv_id = "1527901666003013632-2101516049212686336"

def fetch_events(token, conv_id, pagination_token)
  params = "max_results=100&dm_event.fields=id,text,event_type,dm_conversation_id,created_at,sender_id"
  params += "&pagination_token=#{pagination_token}" if pagination_token.present?
  uri = URI("https://api.twitter.com/2/dm_conversations/#{conv_id}/dm_events?#{params}")
  req = Net::HTTP::Get.new(uri)
  req['Authorization'] = "Bearer #{token}"
  resp = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |h| h.request(req) }
  { code: resp.code.to_i, body: JSON.parse(resp.body.to_s) }
rescue => e
  { code: -1, body: { 'error' => e.message } }
end

all_events = []
seen_meta = {}

# 第一页
r = fetch_events(token, conv_id, nil)
puts "第一页 code=#{r[:code]}"
meta = r[:body]['meta'].to_h
seen_meta[:first] = meta
Array(r[:body]['data']).each { |ev| all_events << ev }
puts "  第一页 meta=#{meta.inspect} 条数=#{Array(r[:body]['data']).size}"

# 沿着 next_token 方向翻到底
t = meta['next_token']
steps = 0
while t.present? && steps < 20
  rr = fetch_events(token, conv_id, t)
  m = rr[:body]['meta'].to_h
  data = Array(rr[:body]['data'])
  data.each { |ev| all_events << ev }
  steps += 1
  puts "  [next方向 #{steps}] token=#{t[0,8]}... meta=#{m.inspect} 条数=#{data.size}"
  nxt = m['next_token']
  break if nxt.blank? || nxt == t
  t = nxt
end

# 沿着 previous_token 方向翻到底
t = meta['previous_token']
steps = 0
while t.present? && steps < 20
  rr = fetch_events(token, conv_id, t)
  m = rr[:body]['meta'].to_h
  data = Array(rr[:body]['data'])
  data.each { |ev| all_events << ev }
  steps += 1
  puts "  [prev方向 #{steps}] token=#{t[0,8]}... meta=#{m.inspect} 条数=#{data.size}"
  prv = m['previous_token']
  break if prv.blank? || prv == t
  t = prv
end

# 去重（按 id）
uniq = all_events.uniq { |ev| ev['id'] }
puts "\n=== 去重后共 #{uniq.size} 条事件 ==="
uniq.sort_by { |ev| ev['created_at'].to_s }.each do |ev|
  tag = ev['sender_id'].to_s == self_id ? '[我方]' : '[对方]'
  puts "  #{tag} at=#{ev['created_at']} sender=#{ev['sender_id']} text=#{ev['text'].to_s.truncate(60)}"
end
