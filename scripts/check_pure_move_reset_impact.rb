require_relative "../config/environment"

# 检查：把「已下载但 raw_oss_url 被清空」的源视频重置回待下载，是否会影响到剪映/混剪。
# 只做检查，不做任何修改。
#
# 用法：RAILS_ENV=production bundle exec rails runner scripts/check_pure_move_reset_impact.rb

# 结果输出到文件（内容较多，避免终端复制）
LOG_FILE = File.join(Rails.root, 'log', 'pure_move_reset_impact_check.log')
STDOUT.puts "检查结果将写入：#{LOG_FILE}"
$stdout = File.open(LOG_FILE, 'w')
$stderr = $stdout

move_work_type    = WorkMode.for_model(MoveTask).name      # 搬运剪映
hunjian_work_type = WorkMode.for_model(HunjianTask).name   # 搬运混剪
pure_work_type    = WorkMode.for_model(PureMoveTask).name  # 纯搬运

puts "=" * 76
puts "纯搬运源视频重置影响检查"
puts "检查时间：#{Time.current.strftime('%Y-%m-%d %H:%M:%S')}"
puts "=" * 76

# 失效源视频：已下载但 raw_oss_url 被清空（StorageCleaner 误删所致）
broken_videos = MoveVideo.where(status: :downloaded, raw_oss_url: nil)
broken_themes = broken_videos.distinct.pluck(:theme).compact

puts ""
puts "【一】有失效源视频的主题及其账号分布"
puts "-" * 76
if broken_themes.empty?
  puts "（无失效源视频，无需处理）"
else
  broken_themes.each do |theme|
    pure    = Account.active.where(theme: theme, work_type: pure_work_type).count
    move    = Account.active.where(theme: theme, work_type: move_work_type).count
    hunjian = Account.active.where(theme: theme, work_type: hunjian_work_type).count

    tag = if pure > 0 && (move > 0 || hunjian > 0)
            "混合主题（纯搬运 + 剪映/混剪账号都有）"
          elsif pure > 0
            "纯搬运主题"
          else
            "非纯搬运主题（只有剪映/混剪账号）"
          end
    puts "主题「#{theme}」 纯搬运=#{pure} 搬运剪映=#{move} 搬运混剪=#{hunjian} → #{tag}"
  end
end

puts ""
puts "【二】逐条失效源视频影响判定"
puts "-" * 76
safe = 0
risky = 0

broken_videos.group_by(&:theme).sort.each do |theme, videos|
  puts ""
  puts "主题「#{theme || '（无主题）'}」（#{videos.size} 条）"

  videos.each do |v|
    move_cnt    = MoveTask.where(move_video_id: v.id).count
    hunjian_cnt = HunjianTask.where("FIND_IN_SET(?, move_video_ids)", v.id).count
    pure_cnt    = PureMoveTask.where(move_video_id: v.id).count

    # 该主题当前是否有纯搬运正常账号
    pure_account = Account.active.where(theme: theme, work_type: pure_work_type).exists?

    if !pure_account
      risky += 1
      tag = "有影响（非纯搬运主题，重置会打断/重复剪映混剪）"
    elsif move_cnt > 0 || hunjian_cnt > 0
      risky += 1
      tag = "有影响（被剪映#{move_cnt}条/混剪#{hunjian_cnt}条引用）"
    else
      safe += 1
      tag = "安全（纯搬运主题，无剪映/混剪引用）"
    end

    puts "  源视频##{v.id} 剪映=#{v.jianying_status} 混剪=#{v.hunjian_status} | MoveTask=#{move_cnt} HunjianTask=#{hunjian_cnt} PureMoveTask=#{pure_cnt} | #{tag}"
  end
end

puts ""
puts "【三】各主题待下载库存（pending_download）"
puts "-" * 76
stock = MoveVideo.where(status: :pending_download).group(:theme).count
if stock.empty?
  puts "（所有主题待下载均为 0）"
else
  stock.sort_by { |_, c| c }.each do |theme, c|
    puts "主题「#{theme}」: 待下载 #{c} 条"
  end
end

puts ""
puts "=" * 76
puts "汇总：安全可重置 #{safe} 条，有影响 #{risky} 条（有影响的不能简单重置）"
puts "=" * 76
