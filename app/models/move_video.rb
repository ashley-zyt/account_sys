# == Schema Information
#
# Table name: move_videos
#
#  id                                                                                    :bigint           not null, primary key
#  download_started_at(下载领取时间)                                                     :datetime
#  downloaded_at(下载完成时间)                                                           :datetime
#  error_msg(错误信息/失败原因)                                                          :text(65535)
#  hunjian_status(混剪流程状态 待混剪/混剪中/已完成/失败)                                :integer          default("pending"), not null
#  jianying_status(剪映流程状态 待剪映/剪映中/已完成/失败)                               :integer          default("pending"), not null
#  platforms(目标平台列表，逗号分隔，如 youtube,facebook,twitter,tiktok)                 :string(255)
#  process_started_at(剪映领取时间)                                                      :datetime
#  processed_at(剪映完成时间)                                                            :datetime
#  raw_oss_url(下载后原始视频 OSS URL)                                                   :text(65535)
#  source_account_url(来源账号主页链接)                                                  :string(255)
#  source_title(原视频标题)                                                              :string(255)
#  source_video_url(源视频链接（核心幂等）)                                              :string(255)      not null
#  status(状态 pending_download/downloading/pending_process/processing/processed/failed) :integer          default("pending_download"), not null
#  theme(内容主题)                                                                       :string(255)
#  created_at                                                                            :datetime         not null
#  updated_at                                                                            :datetime         not null
#  group_id(视频组UUID，多平台 move_task 共享)                                           :string(255)      not null
#
# Indexes
#
#  idx_move_videos_source_video_url_theme  (source_video_url,theme) UNIQUE
#  idx_move_videos_status_created          (status,created_at)
#  index_move_videos_on_group_id           (group_id)
#  index_move_videos_on_hunjian_status     (hunjian_status)
#  index_move_videos_on_jianying_status    (jianying_status)
#  index_move_videos_on_status             (status)
#
class MoveVideo < ApplicationRecord
  has_many :move_tasks, dependent: :nullify
  has_many :pure_move_tasks, dependent: :nullify

  DEFAULT_PLATFORMS = %w[youtube facebook instagram twitter tiktok].freeze

  # 下载优先级文件：每晚 23:00 重建，存「搬运混剪」各主题库存可用天数排序，供下载顺序读取
  DOWNLOAD_ORDER_FILE = Rails.root.join('storage', 'download_theme_order.json')
  # 每次只保留「最缺资源」的前 N 个主题参与下载（之间平均轮询）
  DOWNLOAD_TOP_N = 6
  # 待下载源视频低库存阈值：前 N 名主题中低于该值的，发钉钉提醒补充
  LOW_PENDING_THRESHOLD = 500

  # 下载主题白名单：下载软件只在以下主题之间「平均轮询」下载，其余主题（如武颜集萃/舞男/御马飞驰/中国美食制作）不参与下载。
  # 主题名与 config/theme_config.yml 的 key（即 move_video.theme 实际存值）精确一致。
  # DOWNLOAD_THEMES = %w[
  #   中国舞 中式养生 魔性音乐 魔性舞蹈 中国服饰变装 中国帅哥美女 治愈插花
  #   动物萌宠 AI萌娃 日式萝莉 中国中式妆容 中国IP盲盒 中国机器人
  # ].freeze
  DOWNLOAD_THEMES = %w[
    AI萌娃 舞男 日式萝莉
  ].freeze

  # 下载状态（status）：只跟踪「源视频是否已下载到 OSS」
  enum status: {
    pending_download: 0,  # 待下载（录入后初始）
    downloading: 1,       # 下载中（下载软件已 claim，回调前）
    downloaded: 2,        # 下载完成（raw_oss_url 已回写）
    failed: 3             # 下载失败
  }

  # 剪映流程状态（与混剪并行，互不影响）
  # _prefix: :jianying 生成 jianying_pending?/jianying_processing? 等，
  # 避免与 status / hunjian_status 的 failed?/pending?/processing?/completed? 方法名冲突
  enum jianying_status: {
    pending: 0,     # 待剪映
    processing: 1,  # 剪映中
    completed: 2,   # 已完成
    failed: 3       # 失败
  }, _prefix: :jianying

  # 混剪流程状态（与剪映并行，互不影响）
  enum hunjian_status: {
    pending: 0,     # 待混剪
    processing: 1,  # 混剪中
    completed: 2,   # 已完成
    failed: 3       # 失败
  }, _prefix: :hunjian

  validates :source_video_url, presence: true, uniqueness: { scope: :theme }
  validates :group_id, presence: true

  scope :pending_download, -> { where(status: :pending_download) }
  # 待剪映：下载完成 + 剪映流程未开始
  scope :pending_process, -> { where(status: :downloaded, jianying_status: :pending) }
  # 待混剪：下载完成 + 混剪流程未开始
  scope :pending_hunjian, -> { where(status: :downloaded, hunjian_status: :pending) }

  def self.ransackable_attributes(auth_object = nil)
    %w[id source_video_url source_title source_account_url theme group_id platforms status
       jianying_status hunjian_status raw_oss_url error_msg created_at updated_at]
  end

  def self.ransackable_associations(auth_object = nil)
    %w[move_tasks]
  end

  # 状态中文标签（admin 展示用）
  STATUS_LABELS = {
    'pending_download' => '待下载',
    'downloading' => '下载中',
    'downloaded' => '已下载',
    'failed' => '下载失败'
  }.freeze

  JIANYING_STATUS_LABELS = {
    'pending' => '待剪映',
    'processing' => '剪映中',
    'completed' => '已完成',
    'failed' => '剪映失败'
  }.freeze

  HUNJIAN_STATUS_LABELS = {
    'pending' => '待混剪',
    'processing' => '混剪中',
    'completed' => '已完成',
    'failed' => '混剪失败'
  }.freeze

  def self.human_status(status)
    key = status.to_s
    STATUS_LABELS[key] || key
  end

  def human_status
    self.class.human_status(status)
  end

  def jianying_status_label
    JIANYING_STATUS_LABELS[jianying_status] || jianying_status
  end

  def hunjian_status_label
    HUNJIAN_STATUS_LABELS[hunjian_status] || hunjian_status
  end

  # 兼容旧单状态机的字符串状态（供外部「搬运剪映」客户端拉取/对账用）。
  # 旧 status 六态：pending_download / downloading / pending_process / processing / processed / failed
  # 新模型拆成 status(下载) + jianying_status(剪映) + hunjian_status(混剪)。
  # 此处从「剪映流程视角」把下载状态 + 剪映状态映射回旧字符串，保持外部接口稳定不变。
  def legacy_status
    case status
    when 'pending_download', 'downloading', 'failed'
      status
    when 'downloaded'
      case jianying_status
      when 'processing' then 'processing'
      when 'completed'  then 'processed'
      when 'failed'     then 'failed'
      else 'pending_process'
      end
    else
      'pending_download'
    end
  end

  # 录入：find_or_create 幂等，重复录入同一 (source_video_url, theme) 返回已存在记录，不重置状态。
  # 同一源视频可归属多个主题（对标账号配置在多个主题下），故去重键包含 theme。
  def self.create_from_import!(source_video_url:, source_account_url:, theme:, platforms:, source_title: nil)
    find_or_create_by!(source_video_url: source_video_url, theme: theme) do |v|
      v.source_title = source_title
      v.source_account_url = source_account_url
      v.theme = theme
      v.group_id = SecureRandom.uuid
      v.platforms = platforms
      v.status = :pending_download
    end
  end

  # 从抖音视频列表 HTML（source.txt 内容）批量入库：解析 /video/ID + alt 标题，
  # 按 source_url 匹配到的所有主题，每个主题各建一条 move_video（pending_download）。
  # 供脚本/接口直接调用，避免大 HTML 走 HTTP 传参。
  # @return [Hash] { themes:, total:, created:, skipped: }
  def self.import_from_html!(source_url:, html:, platforms: nil)
    themes = ThemeConfig.match_themes(source_url)
    raise "来源账号未配置主题，拒绝入库" if themes.empty?

    items = html.to_s.scan(/<a href="\/video\/(\d+)"[^>]*>.*?alt="([^"]*)"/m)
    raise "未在 html 中解析到视频链接" if items.empty?

    platforms_str = platforms.presence || DEFAULT_PLATFORMS.join(',')

    created = 0
    skipped = 0

    items.each do |video_id, title|
      video_url = "https://www.douyin.com/video/#{video_id}"
      themes.each do |theme|
        begin
          create_from_import!(
            source_video_url: video_url,
            source_account_url: source_url,
            theme: theme,
            platforms: platforms_str,
            source_title: CGI.unescapeHTML(title).presence
          )
          created += 1
        rescue ActiveRecord::RecordNotUnique
          skipped += 1
        end
      end
    end

    { themes: themes, total: items.size * themes.size, created: created, skipped: skipped }
  end

  # 从 backup_unpublished_video_urls 产生的 JSON 批量导入历史未发布视频
  # 去重策略（双重保障）：
  #   1. 内存去重：按 [source_video_url, theme] 去重，JSON 内重复的只保留首条
  #   2. DB 去重：find_or_create_by + (source_video_url, theme) UNIQUE 索引，已存在的跳过（不覆盖进度）
  # 已存在的 move_video 不更新（避免覆盖已下载/已剪映的进度），仅新建缺失的为 pending_download
  # @param path [String, Pathname] 备份 JSON 文件路径
  # @return [Hash] { path:, total_records:, unique_records:, created:, skipped:, failed: }
  def self.import_from_backup!(path:)
    path = path.to_s
    raise "备份文件不存在：#{path}" unless File.exist?(path)

    records = Array(JSON.parse(File.read(path))["records"])

    # 内存去重：按 [source_video_url, theme] 去重，保留首条
    seen = {}
    unique_records = records.each_with_object([]) do |record, acc|
      video_url = record["video_url"].to_s.strip
      theme = record["theme"]
      key = [video_url, theme]
      next if video_url.blank? || seen.key?(key)
      seen[key] = true
      acc << record
    end

    created = 0
    skipped = 0
    failed = 0

    unique_records.each do |record|
      video_url = record["video_url"].to_s.strip
      theme = record["theme"]
      platforms = Array(record["platforms"]).map(&:to_s).reject(&:blank?).join(",")
      platforms = DEFAULT_PLATFORMS.join(",") if platforms.blank?

      existed = exists?(source_video_url: video_url, theme: theme)
      find_or_create_by!(source_video_url: video_url, theme: theme) do |v|
        v.source_title = record["source_title"].presence || record["title"]
        v.source_account_url = record["source_account_url"]
        v.theme = theme
        v.group_id = record["group_id"].presence || SecureRandom.uuid
        v.platforms = platforms
        v.status = :pending_download
      end
      existed ? skipped += 1 : created += 1
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
      failed += 1
      warn "导入失败 video_url=#{video_url}：#{e.message}"
    end

    {
      path: path,
      total_records: records.size,
      unique_records: unique_records.size,
      created: created,
      skipped: skipped,
      failed: failed
    }
  end

  # ---------- 下载阶段领取（前 N 名主题平均轮询） ----------
  # 拉取一条 pending_download 并原子置为 downloading，并发安全。
  # 主题集合来自每晚 23:00 重建的库存排序文件的前 N 名（最缺资源），
  # 在这些主题之间「平均轮询」：选最久没下载过的主题，一次一个轮流。
  # @return [MoveVideo, nil] 领取到的视频（已 reload 为 downloading），无则 nil
  def self.claim_for_download!
    ordered = download_order_themes

    if ordered.any?
      last_claimed = where(theme: ordered).group(:theme).maximum(:download_started_at)
      ordered.sort_by { |t| last_claimed[t] || Time.at(0) }.each do |theme|
        record = pending_download.where(theme: theme).order(created_at: :asc).first
        return record if record&.claim_download!
      end
      return nil
    end

    # 兜底：排序文件还没生成（23:00 前），退回按时间取最早的待下载源视频
    pending_download.order(created_at: :asc).limit(50).each do |record|
      return record if record.claim_download!
    end
    nil
  end

  # 修复纯搬运主题被误删源视频：删除失效的 PureMoveTask，并把源视频重置回待下载重新下载。
  # 仅处理「纯搬运主题」（有纯搬运正常账号），不碰剪映/混剪主题，避免打断/重复剪映混剪。
  # @return [Hash] { tasks_deleted:, videos_reset: }
  def self.repair_broken_pure_move_sources!
    themes = pure_move_themes
    return { tasks_deleted: 0, videos_reset: 0 } if themes.empty?

    broken_videos = where(status: :downloaded, raw_oss_url: nil, theme: themes)
    move_video_ids = broken_videos.pluck(:id)
    return { tasks_deleted: 0, videos_reset: 0 } if move_video_ids.empty?

    broken_tasks = PureMoveTask.where(move_video_id: move_video_ids).where.not(status: [:success, :claimed])

    # 已发活（waiting/executing）的任务先释放归属，避免迟到回调归档错乱
    active_uuids = broken_tasks.where(status: [:waiting_publish, :executing]).pluck(:task_uuid)
    TaskAssignment.release_many!(active_uuids, '纯搬运源视频误删，任务删除重建') if active_uuids.any?

    # 1. 删除失效任务（重新下载后 create_pure_move_tasks! 的 find_or_create_by! 才能重建）
    tasks_deleted = broken_tasks.delete_all

    # 2. 重置源视频为待下载，重新下载
    videos_reset = broken_videos.update_all(
      status: MoveVideo.statuses[:pending_download],
      raw_oss_url: nil,
      jianying_status: MoveVideo.jianying_statuses[:pending],
      hunjian_status: MoveVideo.hunjian_statuses[:pending],
      download_started_at: nil,
      downloaded_at: nil,
      error_msg: '源视频文件曾被误删，重置重新下载',
      updated_at: Time.current
    )

    Rails.logger.info "[MoveVideo] 修复纯搬运源视频误删：删除失效任务 #{tasks_deleted}，重置源视频 #{videos_reset}"

    { tasks_deleted: tasks_deleted, videos_reset: videos_reset }
  end

  # 每晚 23:00 重建下载优先级：统计各「下载驱动模式」（搬运剪映 + 搬运混剪 + 纯搬运）各主题库存可用天数，
  # 按无库存→低天数→高天数排序写文件（多平台取最缺的那个平台为准）。
  # @return [Array<String>] 排序后的主题名数组
  def self.rebuild_download_order!(date: Date.today)
    # 先清理纯搬运主题被误删源视频对应的失效任务，并重置源视频回待下载，让库存统计准确、及时补源
    repair_broken_pure_move_sources!

    # 参与下载优先级统计的资源队列：都直接消费 move_videos 源视频
    task_models = [HunjianTask, PureMoveTask, MoveTask]

    account_counts = {}
    pending_counts = {}
    task_models.each do |task_model|
      work_type = WorkMode.for_model(task_model).name
      account_counts.merge!(Account.active.where(work_type: work_type).group(:theme, :platform).count)
      pending_counts.merge!(task_model.where(status: :pending).group(:theme, :platform).count)
    end

    min_days = {}
    account_counts.each do |(theme, platform), active_accounts|
      pending = pending_counts[[theme, platform]].to_i
      days = pending.to_f / active_accounts
      min_days[theme] = days if min_days[theme].nil? || days < min_days[theme]
    end

    video_counts = pending_download.group(:theme).count

    ordered = min_days.keys.sort_by { |t| [min_days[t], -video_counts[t].to_i] }
    top = ordered.first(DOWNLOAD_TOP_N)

    # 低库存提醒：前 N 名主题中待下载源视频不足阈值的，发钉钉提醒补充
    low_themes = top.select { |t| video_counts[t].to_i < LOW_PENDING_THRESHOLD }
    notify_low_pending(low_themes.map { |t| [t, video_counts[t].to_i] }) if low_themes.any?

    payload = {
      stat_date: date.strftime('%Y-%m-%d'),
      generated_at: Time.current.strftime('%Y-%m-%d %H:%M:%S'),
      themes: top.map do |t|
        { theme: t, min_available_days: min_days[t], pending_videos: video_counts[t].to_i }
      end
    }

    FileUtils.mkdir_p(File.dirname(DOWNLOAD_ORDER_FILE))
    File.write(DOWNLOAD_ORDER_FILE, JSON.pretty_generate(payload))
    top
  end

  # 待下载源视频低库存提醒：把「待下载 < 阈值」的主题发钉钉（机器人 zyt接收/养号）
  def self.notify_low_pending(list)
    lines = list.map { |theme, count| "- #{theme}：待下载 #{count} 条" }.join("\n")
    content = "以下主题待下载源视频已低于 #{LOW_PENDING_THRESHOLD} 条，请及时补充源视频：\n\n#{lines}"
    Dingtalk.send_markdown(:agic_zyt, "源视频下载库存不足", content)
  rescue => e
    Rails.logger.error "[MoveVideo] 低库存提醒发送失败: #{e.message}"
  end

  # 读取下载优先级文件，返回按紧急度排序的主题名数组；文件不存在/解析失败返回 []
  def self.download_order_themes
    return [] unless File.exist?(DOWNLOAD_ORDER_FILE)

    data = JSON.parse(File.read(DOWNLOAD_ORDER_FILE))
    Array(data['themes']).map { |e| e['theme'] }.compact
  rescue => e
    Rails.logger.error "[MoveVideo] 读取下载优先级文件失败: #{e.message}"
    []
  end

  def claim_download!
    now = Time.current
    updated = self.class
      .where(id: id, status: MoveVideo.statuses[:pending_download])
      .update_all(status: MoveVideo.statuses[:downloading], download_started_at: now, updated_at: now)
    updated == 1 ? reload : false
  end

  # 下载完成回调：downloading → downloaded，写 raw_oss_url。
  # - 普通主题：剪映/混剪两条流程均进入「待」状态；
  # - 纯搬运主题（该主题下有「工作模式=纯搬运」的正常账号）：跳过剪映/混剪，直接用原视频建 PureMoveTask。
  def mark_downloaded!(raw_oss_url)
    raise StateError, "当前状态 #{status} 不允许标记下载完成" unless downloading?

    if pure_move_theme?
      update!(
        status: :downloaded,
        jianying_status: :completed,
        hunjian_status: :completed,
        raw_oss_url: raw_oss_url,
        downloaded_at: Time.current,
        error_msg: nil
      )
      create_pure_move_tasks!
    else
      update!(
        status: :downloaded,
        jianying_status: :pending,
        hunjian_status: :pending,
        raw_oss_url: raw_oss_url,
        downloaded_at: Time.current,
        error_msg: nil
      )
    end
  end

  # ---------- 剪映阶段领取（原子） ----------
  # 拉取一条「待剪映」并原子置为「剪映中」，并发安全
  # @return [MoveVideo, nil]
  def self.claim_for_processing!
    pending_process.order(created_at: :asc).limit(50).each do |record|
      return record if record.claim_process!
    end
    nil
  end

  def claim_process!
    now = Time.current
    updated = self.class
      .where(id: id, status: MoveVideo.statuses[:downloaded], jianying_status: MoveVideo.jianying_statuses[:pending])
      .update_all(jianying_status: MoveVideo.jianying_statuses[:processing], process_started_at: now, updated_at: now)
    updated == 1 ? reload : false
  end

  # 剪映完成回调：剪映中 → 已完成，并按 platforms 创建多平台 move_task
  # 成片 OSS URL 写到每条 move_task.oss_url（与 jianying_task 等资源队列一致，发布时直接用）
  def mark_processed!(processed_oss_url)
    raise StateError, "当前剪映状态 #{jianying_status} 不允许标记剪映完成" unless jianying_processing?

    transaction do
      update!(
        jianying_status: :completed,
        processed_at: Time.current,
        error_msg: nil
      )
      create_move_tasks!(processed_oss_url)
    end
  end

  # ---------- 混剪阶段领取（原子） ----------
  # 拉取一条「待混剪」并原子置为「混剪中」，并发安全
  # @return [MoveVideo, nil]
  def self.claim_for_hunjian!
    pending_hunjian.order(created_at: :asc).limit(100).each do |record|
      return record if record.claim_hunjian!
    end
    nil
  end

  # 批量认领「待混剪」源视频（混剪程序一次性认领一大批，逐个处理）
  # @param limit [Integer] 最多认领条数
  # @return [Array<MoveVideo>] 成功认领的视频（已置「混剪中」）
  def self.claim_hunjian_batch!(limit: 100)
    claimed = []
    pending_hunjian.order(created_at: :asc).limit(limit).each do |record|
      claimed << record if record.claim_hunjian!
    end
    claimed
  end

  def claim_hunjian!
    now = Time.current
    updated = self.class
      .where(id: id, status: MoveVideo.statuses[:downloaded], hunjian_status: MoveVideo.hunjian_statuses[:pending])
      .update_all(hunjian_status: MoveVideo.hunjian_statuses[:processing], process_started_at: now, updated_at: now)
    updated == 1 ? reload : false
  end

  # 混剪完成回调：混剪中 → 已完成
  def mark_hunjian_completed!
    raise StateError, "当前混剪状态 #{hunjian_status} 不允许标记混剪完成" unless hunjian_processing?
    update!(hunjian_status: :completed, error_msg: nil)
  end

  # 混剪失败回调：混剪中 → 失败
  def mark_hunjian_failed!(error_msg)
    update!(hunjian_status: :failed, error_msg: error_msg)
  end

  # 下载失败回调
  def mark_download_failed!(error_msg)
    update!(status: :failed, error_msg: error_msg)
  end

  # 剪映失败回调
  def mark_jianying_failed!(error_msg)
    update!(jianying_status: :failed, error_msg: error_msg)
  end

  # ---------- 私有 ----------

  # 剪映成功后，按 platforms 为每个平台创建一条 move_task（pending）
  # (move_video_id, platform) 唯一索引兜底幂等
  # 成片 OSS URL 写入 move_task.oss_url，发布时直接读取
  def create_move_tasks!(processed_oss_url)
    # 只在该主题「搬运剪映」模式下还有正常账号的平台建任务，无账号平台跳过
    allowed = Account.active_platforms_for(theme: theme, work_type: WorkMode.for_model(MoveTask).name)

    platforms_list.each do |platform_name|
      next unless allowed.include?(platform_name)
      platform_value = MoveTask.platforms[platform_name.strip.to_sym]
      next unless platform_value

      MoveTask.find_or_create_by!(move_video_id: id, platform: platform_value) do |t|
        t.theme = theme
        t.title = ThemeConfig.random_title(theme)
        t.group_id = group_id
        t.status = :pending
        t.oss_url = processed_oss_url
      end
    end
  end

  # 纯搬运主题集合：所有「工作模式=纯搬运」的正常账号对应的主题名。
  # 纯搬运的判定以账号工作模式为准，而非主题名前缀。
  def self.pure_move_themes
    Account.active
      .where(work_type: WorkMode.for_model(PureMoveTask).name)
      .distinct.pluck(:theme)
      .compact
  end

  # 是否属于纯搬运：该主题下存在「工作模式=纯搬运」的正常账号
  def pure_move_theme?
    return false if theme.blank?
    self.class.pure_move_themes.include?(theme)
  end

  # 纯搬运下载完成后，按该主题「纯搬运」模式下有正常账号的平台，各建一条 PureMoveTask（pending）
  # (move_video_id, platform) 唯一索引兜底幂等；oss_url 直接用原始视频 raw_oss_url
  def create_pure_move_tasks!
    allowed = Account.active_platforms_for(theme: theme, work_type: WorkMode.for_model(PureMoveTask).name)

    allowed.each do |platform_name|
      platform_value = PureMoveTask.platforms[platform_name.to_s.strip.to_sym]
      next unless platform_value

      PureMoveTask.find_or_create_by!(move_video_id: id, platform: platform_value) do |t|
        t.theme = theme
        t.title = ThemeConfig.random_title(theme)
        t.group_id = group_id
        t.status = :pending
        t.oss_url = raw_oss_url
      end
    end
  end

  # 补建纯搬运资源队列：扫描所有「已下载」的纯搬运主题视频，确保它们都有对应的 PureMoveTask。
  # 覆盖两类遗漏：① 纯搬运功能上线前就已下载完成的历史视频；② 下载完成时该主题还没有纯搬运账号、
  # 后来补了账号的视频。幂等，可重复执行。
  # @return [Hash] { scanned:, created: }
  def self.backfill_pure_move_tasks!
    scope = where(status: :downloaded).where(theme: pure_move_themes)
    total = scope.count
    created = 0

    scope.find_each do |video|
      # 纯搬运不走剪映/混剪；历史数据若还停留在 pending，纠正为 completed，避免被剪映/混剪误领取
      if video.jianying_status != 'completed' || video.hunjian_status != 'completed'
        video.update_columns(
          jianying_status: MoveVideo.jianying_statuses[:completed],
          hunjian_status: MoveVideo.hunjian_statuses[:completed],
          updated_at: Time.current
        )
      end

      before = PureMoveTask.where(move_video_id: video.id).count
      video.create_pure_move_tasks!
      created += PureMoveTask.where(move_video_id: video.id).count - before
    end

    { scanned: total, created: created }
  end

  # 平台列表（逗号分隔 → 数组），缺省回退到默认 4 平台
  def platforms_list
    raw = platforms.to_s.strip
    list = raw.split(',').map(&:strip).reject(&:blank?)
    list.any? ? list : DEFAULT_PLATFORMS
  end

  # ---------- 删除（含 OSS 同步删除） ----------
  # OSS 杭州区域 endpoint（bucket 名从 URL host 自动解析，无需硬编码）
  OSS_ENDPOINT = 'https://oss-cn-hangzhou.aliyuncs.com'.freeze

  # 删除单条 move_video，并同步删除其名下的 OSS 视频文件（原始视频 raw_oss_url + 关联成片）。
  #
  # 策略：
  #   1. 先收集要删的 OSS URL（删库前必须拿到，记录删完就无法回溯）
  #   2. 事务内删除 DB 记录（move_tasks 可选连带删除，move_video 本体 destroy!）
  #   3. 事务外删除 OSS 文件（尽力而为：404 视为已不存在，OSS 失败不影响 DB 删除结果）
  #
  # @param delete_move_tasks [Boolean] 是否连带删除关联 move_tasks 及其成片 OSS
  #        true  → 彻底删除这条视频的所有产物（raw 原始视频 + 成片 + move_tasks 记录）
  #        false → 只删 move_video 与 raw 原始视频；move_tasks 走 dependent: :nullify 保留，成片 OSS 不动
  # @param delete_oss [Boolean] 是否删除 OSS 文件，默认 true（置 false 可只删库、留文件）
  # @return [Hash] { deleted_video:, deleted_tasks:, oss_ok:, oss_failed:, oss_skipped:, oss_urls:, oss_errors: }
  def destroy_with_oss!(delete_move_tasks: true, delete_oss: true)
    # ① 先收集要删的 OSS URL
    oss_urls = []
    oss_urls << raw_oss_url if raw_oss_url.present?
    oss_urls += move_tasks.where.not(oss_url: [nil, '']).pluck(:oss_url) if delete_move_tasks
    oss_urls = oss_urls.compact.map(&:to_s).reject(&:blank?).uniq

    deleted_tasks = 0
    transaction do
      deleted_tasks = move_tasks.delete_all if delete_move_tasks
      # delete_move_tasks=false 时，剩余 move_tasks 由 dependent: :nullify 置空引用并保留
      destroy!
    end

    # ② 删除 OSS 文件（尽力而为，失败只记录不抛出）
    oss_ok = oss_failed = oss_skipped = 0
    oss_errors = []
    if delete_oss
      oss_urls.each do |url|
        status, msg = self.class.send(:delete_oss_object, url)
        case status
        when :ok   then oss_ok += 1
        when :skip then oss_skipped += 1
        when :fail
          oss_failed += 1
          oss_errors << "#{url[0, 80]}: #{msg}"
        end
      end
    else
      oss_skipped = oss_urls.size
    end

    {
      deleted_video: 1,
      deleted_tasks: deleted_tasks,
      oss_ok: oss_ok,
      oss_failed: oss_failed,
      oss_skipped: oss_skipped,
      oss_urls: oss_urls,
      oss_errors: oss_errors
    }
  end

  # 批量删除：对传入的集合逐条调用 destroy_with_oss!，返回汇总统计。
  # 用法示例：
  #   MoveVideo.destroy_all_with_oss!(MoveVideo.where(status: :failed))
  #   MoveVideo.destroy_all_with_oss!(MoveVideo.where('created_at < ?', 7.days.ago))
  #   MoveVideo.destroy_all_with_oss!(MoveVideo.where(id: [1, 2, 3]), delete_move_tasks: false)
  # @return [Hash] { deleted_video:, deleted_tasks:, oss_ok:, oss_failed:, oss_skipped:, oss_errors: }
  def self.destroy_all_with_oss!(records = nil, delete_move_tasks: true, delete_oss: true)
    records ||= all
    summary = { deleted_video: 0, deleted_tasks: 0, oss_ok: 0, oss_failed: 0, oss_skipped: 0, oss_errors: [] }
    records.find_each do |video|
      r = video.destroy_with_oss!(delete_move_tasks: delete_move_tasks, delete_oss: delete_oss)
      summary[:deleted_video] += r[:deleted_video]
      summary[:deleted_tasks] += r[:deleted_tasks]
      summary[:oss_ok] += r[:oss_ok]
      summary[:oss_failed] += r[:oss_failed]
      summary[:oss_skipped] += r[:oss_skipped]
      summary[:oss_errors].concat(r[:oss_errors])
    end
    summary
  end

  class << self
    private

    # OSS 凭证是否已配置
    def oss_credentials_configured?
      ENV['ALIYUN_ACCESS_KEY_ID'].present? && ENV['ALIYUN_ACCESS_KEY_SECRET'].present?
    end

    # 从 OSS URL 解析 bucket 与 key（兼容签名 URL，query 参数忽略）
    def parse_oss_url(url)
      require 'uri'
      uri = URI.parse(url.to_s)
      bucket = uri.host.to_s.split('.').first
      key = uri.path.to_s.sub(%r{\A/}, '')
      begin
        key = URI.decode_www_form_component(key)
      rescue StandardError
        # 解码失败则用原始 path
      end
      [bucket, key]
    end

    # 懒加载 OSS client（复用，避免每个文件新建）
    def oss_client
      @oss_client ||= begin
        require 'aliyun/oss'
        Aliyun::OSS::Client.new(
          endpoint: OSS_ENDPOINT,
          access_key_id: ENV['ALIYUN_ACCESS_KEY_ID'],
          access_key_secret: ENV['ALIYUN_ACCESS_KEY_SECRET']
        )
      end
    end

    # 删除单个 OSS 对象，返回 [结果, 消息]；404 视为「已不存在」算成功
    def delete_oss_object(url)
      return [:skip, 'URL 为空'] if url.blank?
      return [:skip, 'OSS 凭证未配置'] unless oss_credentials_configured?

      bucket, key = parse_oss_url(url)
      return [:fail, "无法解析 bucket/key: #{url[0, 80]}"] if bucket.blank? || key.blank?

      oss_client.get_bucket(bucket).delete_object(key)
      [:ok, nil]
    rescue => e
      msg = e.message.to_s
      if msg.include?('404') || msg.include?('NoSuchKey') || msg.include?('NoSuchFile')
        [:ok, '对象已不存在']
      else
        [:fail, msg]
      end
    end
  end

  class StateError < StandardError; end
end
