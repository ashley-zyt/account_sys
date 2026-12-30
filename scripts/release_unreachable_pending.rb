# 回溯：把「待联系(pending) 但已无可私信渠道」的 KOL 归位为「无法联系(unreachable)」。
# 背景：修复前，回调路径停用联系方式后漏了重算 KOL 状态，导致这些 KOL 卡在 pending。
# 判定口径：has_outreachable_contacts? = false（即没有任何 active + 平台可私信 + 账号池支持 的联系方式）
# 用法：
#   bundle exec rails runner scripts/release_unreachable_pending.rb          # 预览
#   bundle exec rails runner scripts/release_unreachable_pending.rb confirm  # 执行

targets = Kol.where(status: :pending).includes(:kol_contacts).select { |k| !k.has_outreachable_contacts? }

puts "=== 待联系但已无可私信渠道的 KOL（将被置为「无法联系」）==="
puts "共 #{targets.size} 个"
targets.each do |k|
  platforms = k.kol_contacts.map(&:platform).join('/')
  puts "  KOL##{k.id}  #{k.name}  [渠道: #{platforms}]"
end

if ARGV[0] == 'confirm'
  n = 0
  targets.each do |k|
    k.update!(status: :unreachable, next_action_at: nil)
    n += 1
  end
  puts "已置「无法联系」#{n} 个 KOL"
else
  puts ""
  puts "预览模式，未改动任何数据。执行：bundle exec rails runner scripts/release_unreachable_pending.rb confirm"
end
