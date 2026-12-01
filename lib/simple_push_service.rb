# 简单版资源推送服务：把已迁走账号对应的资源，转存副本后推送给简单版。
# 转存只发生在「推送」这一步，不影响 account_sys 自身的资源入库/调度/清理逻辑。
class SimplePushService
  # 默认推送的账号（可用 ENV['SIMPLE_ACCOUNT_IDS'] 覆盖，逗号分隔）
  DEFAULT_ACCOUNT_IDS = [62, 152, 529, 530, 536].freeze
  # 每个账号每次推送的资源条数
  PUSH_LIMIT = 20

  class << self
    # 推送默认账号（或 ENV 指定的账号），供定时任务调用
    def push_all
      raw = ENV['SIMPLE_ACCOUNT_IDS'].presence || DEFAULT_ACCOUNT_IDS.join(',')
      ids = raw.split(',').map(&:to_i).reject(&:zero?)
      push(account_ids: ids)
    end

    # 推送指定账号的待发布资源（每个账号最多 PUSH_LIMIT 条）
    # @param account_ids [Array<Integer>]
    # @return [Hash] { pushed:, errors: }
    def push(account_ids:)
      token = SimpleApiClient.login
      raise "无法登录简单版（请配置 SIMPLE_BASE_URL/SIMPLE_EMAIL/SIMPLE_PASSWORD）" if token.blank?

      summary = { pushed: 0, errors: [] }
      Account.where(id: account_ids).find_each do |account|
        begin
          summary[:pushed] += push_account(account, token)
        rescue => e
          summary[:errors] << "account=#{account.id} #{e.message}"
        end
      end
      summary
    end

    private

    # 推送单个账号的待发布资源，返回实际推送条数
    def push_account(account, token)
      task_model = account.task_model_for_work_type
      Rails.logger.warn "[SimplePush] 账号 #{account.id} 无资源队列" and return 0 unless task_model

      tasks = task_model.where(status: :pending, theme: account.theme, platform: account.platform)
                        .order(created_at: :asc).limit(PUSH_LIMIT)

      pushed = 0
      tasks.each do |task|
        begin
          video_url = WorkMode.video_url_for(task)
          next if video_url.blank?

          new_url = transfer_to_simple(video_url)
          next if new_url.blank?

          post_resource(token, task, new_url)
          pushed += 1
        rescue => e
          Rails.logger.error "[SimplePush] 资源 #{task.class.name}##{task.id} 推送异常: #{e.message}"
        end
      end
      pushed
    end

    # 把视频从源 bucket 转存到 account-agic/simple/，返回香港签名 URL
    def transfer_to_simple(url)
      bucket = OssTransfer.bucket_from_url(url)
      key = OssTransfer.key_from_url(url)
      return nil if bucket.blank? || key.blank?
      OssTransfer.move_to_simple(bucket, key)
    end

    # 推送资源到简单版（source_video_id 用「模型类:ID」保证幂等去重）
    def post_resource(token, task, oss_url)
      payload = {
        resources: [{
          source_video_id: "#{task.class.name}:#{task.id}",
          theme: task.theme,
          platform: task.platform.to_s,
          title: task.title.to_s,
          oss_url: oss_url
        }]
      }
      resp = SimpleApiClient.post(token, '/api/v1/resources', payload)
      raise "推送失败: #{resp[:raw]}" unless resp[:code].to_i == 200
      Rails.logger.info "[SimplePush] 已推送 #{task.class.name}##{task.id}（主题=#{task.theme}）"
    end
  end
end
