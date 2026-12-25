# 剪映生产优先级：剪映 与 搬运剪映 两个工作模式共享同一生产资源（同一套剪映生产方），
# 同一时刻只能制作其中一个模式的视频。每晚 23:00 统计两个模式的成品库存（pending），
# 判断哪个模式更缺资源，写文件告知生产方优先制作哪个工作模式、优先做哪个主题。
#
# 口径（与仪表盘低库存预警一致）：
#   - 每个「模式 × 主题 × 平台」：可用天数 = pending 成品数 / 正常账号数（每账号每天发 1 条）。
#   - 主题取最缺平台的可用天数；模式取最缺主题的可用天数。
#   - 优先制作 = 可用天数更小的模式（无正常账号的模式不参与比较）。
#
# 生成文件：storage/production_priority.json（生产方读取）
module ProductionPriority
  FILE_PATH = Rails.root.join('storage', 'production_priority.json')

  # 参与「剪映生产」的两个工作模式 key（同一生产资源）
  MODE_KEYS = %w[jianying move].freeze

  # 每晚 23:00 重建，返回生成的 payload
  def self.rebuild!(date: Date.today)
    modes = MODE_KEYS.map do |key|
      mode = WorkMode.find(key)
      build_mode_data(mode.name, mode.task_model_class)
    end

    # 优先制作：可用天数最小的模式（min_available_days 为 nil 表示无正常账号，不参与比较）
    comparable = modes.reject { |m| m[:min_available_days].nil? }
    priority_mode = comparable.min_by { |m| m[:min_available_days] }&.fetch(:mode)

    payload = {
      stat_date: date.strftime('%Y-%m-%d'),
      generated_at: Time.current.strftime('%Y-%m-%d %H:%M:%S'),
      priority_mode: priority_mode,
      modes: modes
    }

    FileUtils.mkdir_p(File.dirname(FILE_PATH))
    File.write(FILE_PATH, JSON.pretty_generate(payload))
    Rails.logger.info "[ProductionPriority] 生产优先级已生成：优先制作 #{priority_mode}"
    payload
  end

  # 读取当前优先级（文件存在则读文件，否则实时重建一次）
  def self.latest
    if File.exist?(FILE_PATH)
      data = JSON.parse(File.read(FILE_PATH))
      return data if data.is_a?(Hash)
    end
    rebuild!
  rescue => e
    Rails.logger.error "[ProductionPriority] 读取优先级失败: #{e.class} #{e.message}"
    nil
  end

  # 单个模式的库存数据
  def self.build_mode_data(mode_name, task_model)
    account_counts = Account.active.where(work_type: mode_name).group(:theme, :platform).count
    pending_counts = task_model.where(status: :pending).group(:theme, :platform).count

    # 每个主题取最缺平台的可用天数
    theme_days = {}
    account_counts.each do |(theme, platform), accounts|
      pending = pending_counts[[theme, platform]].to_i
      days = pending.to_f / accounts
      theme_days[theme] = days if theme_days[theme].nil? || days < theme_days[theme]
    end

    themes = theme_days.sort_by { |_t, d| d }
                       .map { |t, d| { theme: t, available_days: d.round(2) } }

    {
      mode: mode_name,
      task_model: task_model.name,
      pending_total: task_model.where(status: :pending).count,
      min_available_days: theme_days.values.min&.round(2),
      themes: themes
    }
  end
end
