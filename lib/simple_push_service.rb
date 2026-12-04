# 简单版资源推送服务：把已迁走账号对应主题的「已下载源视频」，转存副本后一次性推送给简单版。
# 简单版统一走纯搬运，用源视频（原始视频），与 account_sys 的混剪成品内容不同，天然避免重复发布。
# 转存只发生在「推送」这一步，不影响 account_sys 自身的资源入库/调度/清理逻辑。
class SimplePushService
  # 默认推送的账号（可用 ENV['SIMPLE_ACCOUNT_IDS'] 覆盖，逗号分隔）
  DEFAULT_ACCOUNT_IDS = [62, 152, 207, 331, 341, 530, 536, 571, 762].freeze
  # 每个账号最多推送的源视频条数
  PUSH_LIMIT = 200

  class << self
    # 推送默认账号（或 ENV 指定的账号）
    def push_all
      raw = ENV['SIMPLE_ACCOUNT_IDS'].presence || DEFAULT_ACCOUNT_IDS.join(',')
      ids = raw.split(',').map(&:to_i).reject(&:zero?)
      push(account_ids: ids)
    end

    # 一次性推送：按规范化主题分组，同主题账号轮流分摊源视频，避免重复。
    # @param account_ids [Array<Integer>]
    # @return [Hash] { pushed:, errors: }
    def push(account_ids:)
      token = SimpleApiClient.login
      raise "无法登录简单版（请配置 SIMPLE_BASE_URL/SIMPLE_EMAIL/SIMPLE_PASSWORD）" if token.blank?

      summary = { pushed: 0, errors: [] }
      accounts = Account.where(id: account_ids).to_a
      groups = accounts.group_by { |a| normalize_theme(a.theme) }

      groups.each do |core_theme, group_accounts|
        videos = MoveVideo.where("theme LIKE ?", "%#{core_theme}%")
                          .where(status: :downloaded)
                          .where.not(raw_oss_url: nil)
                          .where.not(raw_oss_url: '')
                          .order(created_at: :asc)
                          .to_a

        # 轮流分配给该主题下的账号，每账号最多 PUSH_LIMIT 条
        assignment = group_accounts.to_h { |a| [a.id, []] }
        videos.each_with_index do |video, i|
          account = group_accounts[i % group_accounts.size]
          assignment[account.id] << video if assignment[account.id].size < PUSH_LIMIT
        end

        group_accounts.each do |account|
          assignment[account.id].each do |video|
            begin
              new_url = transfer_to_simple(video.raw_oss_url)
              next if new_url.blank?

              post_source_resource(token, account, core_theme, video, new_url)
              summary[:pushed] += 1
            rescue => e
              summary[:errors] << "account=#{account.id} video=#{video.id} #{e.message}"
            end
          end
        end
      end
      summary
    end

    private

    # 主题规范化：去掉「搬运混剪-/搬运剪映-」前缀和「-子类」后缀
    # 例：搬运混剪-动物萌宠 -> 动物萌宠；中式养生-拔罐 -> 中式养生
    def normalize_theme(theme)
      theme.to_s.sub(/^搬运(?:混剪|剪映)-/, '').split('-').first
    end

    # 把视频从源 bucket 转存到 account-agic/simple/，返回香港签名 URL
    def transfer_to_simple(url)
      bucket = OssTransfer.bucket_from_url(url)
      key = OssTransfer.key_from_url(url)
      return nil if bucket.blank? || key.blank?
      OssTransfer.move_to_simple(bucket, key)
    end

    # 推送源视频到简单版（source_video_id 用「MoveVideo:ID」保证幂等去重）
    def post_source_resource(token, account, core_theme, video, oss_url)
      payload = {
        resources: [{
          source_video_id: "MoveVideo:#{video.id}",
          theme: core_theme,
          platform: account.platform.to_s,
          title: ThemeConfig.random_title(video.theme).presence || core_theme.to_s,
          oss_url: oss_url
        }]
      }
      resp = SimpleApiClient.post(token, '/api/v1/resources', payload)
      raise "推送失败: #{resp[:raw]}" unless resp[:code].to_i == 200
      Rails.logger.info "[SimplePush] 已推送源视频 MoveVideo##{video.id}（主题=#{core_theme}）"
    end
  end
end
