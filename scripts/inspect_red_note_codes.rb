# 统计 RedNoteKeyword 的 keyword_code 编码规律，帮助确定人工新增时的下一批编码。
# 用法：bundle exec rails runner scripts/inspect_red_note_codes.rb

codes = RedNoteKeyword.order(:keyword_code).pluck(:keyword_code, :theme)

if codes.empty?
  puts "red_note_keywords 表暂无数据"
  exit
end

puts "总关键词数：#{codes.size}"
puts "=" * 70

# 按首字母分组
groups = codes.group_by { |code, _| (code.to_s.match(/\A[A-Za-z]/)&.to_s || "?").upcase }

groups.keys.sort.each do |letter|
  rows = groups[letter]
  nums = rows.map { |c, _| c.to_s[/\d+/].to_i }.sort
  themes = rows.map(&:last).compact.uniq
  puts "[#{letter}] 共 #{rows.size} 条"
  puts "    数字范围: #{nums.first} ~ #{nums.last}"
  puts "    涉及主题: #{themes.join(' / ')}"
  puts "    样例: #{rows.first(5).map(&:first).join(', ')}"
  puts ""
end

# 非「字母+数字」格式的异常编码
abnormal = codes.reject { |c, _| c.to_s =~ /\A[A-Za-z]\d+\z/ }
if abnormal.any?
  puts "⚠ 以下编码不符合「字母+数字」格式，请留意："
  abnormal.each { |c, t| puts "  #{c}  (theme=#{t})" }
end
