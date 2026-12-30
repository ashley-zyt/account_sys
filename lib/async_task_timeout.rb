# 异步任务类型的超时阈值（秒），配置见 config/async_task_timeouts.yml。
# 供 BrowserTaskRecord.track! 与 AsyncTaskReconciler 统一使用。
module AsyncTaskTimeout
  CONFIG_PATH = Rails.root.join('config', 'async_task_timeouts.yml')
  DEFAULT = 2700 # 45 分钟

  class << self
    def for(task_type)
      map.fetch(task_type.to_s, map['default'] || DEFAULT).to_i
    end

    private

    def map
      @map ||= begin
        File.exist?(CONFIG_PATH) ? (YAML.load_file(CONFIG_PATH) || {}) : {}
      end
    end
  end
end
