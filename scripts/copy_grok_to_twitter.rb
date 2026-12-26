# 把 Grok 模式最新制作的 N 个视频，各补一条 platform=twitter 的 GrokTask。
#
# 场景：之前 Grok 没有 twitter 账号，视频制作后 twitter 平台一直没有可分配的资源；
#       现在补充了 twitter 账号，把最新视频复制一份给 twitter，让新账号有资源可分配。
#
# 用法：
#   bundle exec rails runner scripts/copy_grok_to_twitter.rb              # 预览（默认 50 个视频）
#   bundle exec rails runner scripts/copy_grok_to_twitter.rb 100          # 预览 100 个视频
#   bundle exec rails runner scripts/copy_grok_to_twitter.rb 50 confirm   # 执行
#
# 逻辑：
#   - 按 video_url 去重，取最新 N 个视频（id 倒序）。
#   - 每个视频若已有 twitter 任务则跳过；否则用该视频的一条非 youtube 记录作模板，复制成 twitter。

limit = (ARGV[0].presence || '50').to_i
confirm = ARGV.include?('confirm')

video_urls = GrokTask.where.not(video_url: [nil, ''])
                     .order(id: :desc)
                     .pluck(:video_url)
                     .uniq
                     .first(limit)

created = 0
skipped = 0
rows = []

video_urls.each do |url|
  # 用非 youtube 的记录作模板（twitter 与 facebook/instagram/tiktok 一样用完整 title，youtube 是截断过的）
  template = GrokTask.where(video_url: url)
                     .where.not(platform: :youtube)
                     .order(id: :desc)
                     .first

  if template.nil?
    skipped += 1
    next
  end

  if GrokTask.exists?(video_url: url, platform: :twitter)
    skipped += 1
    next
  end

  if confirm
    GrokTask.create!(
      theme: template.theme,
      video_url: template.video_url,
      prompt: template.prompt,
      grok_image_id: template.grok_image_id,
      title: template.title,
      platform: :twitter,
      status: :pending
    )
  end
  created += 1
  rows << [template.theme, template.title.to_s.truncate(40), url]
end

puts "最新视频数：#{video_urls.size}"
puts "将复制给 twitter：#{created}"
puts "跳过（已有 twitter 任务）：#{skipped}"
puts "---"
rows.each { |theme, title, url| puts "  #{theme} | #{title} | #{url}" }
puts "---"
puts "当前为预览模式（未加 confirm），未做任何修改。确认无误后加 confirm 执行。" unless confirm
