module Api
  module V1
    # muse 视频资源接入接口：供外部来源通过 API 上传视频（传 URL），按主题储备资源。
    # 上传后按主题在 muse 模式下有正常账号的平台建 pending 任务，等调度分配账号发布。
    #
    # 接口：
    #   POST /api/v1/muse                    上传视频（theme + media_url + title/description）
    #   POST /api/v1/muse/upload_signature   OSS 直传凭证（bucket=muse-videos）
    class MuseController < BaseController
      include OssSignedUrl

      BUCKET = 'muse-videos'.freeze
      MAX_SIZE = 500 * 1024 * 1024
      POLICY_EXPIRES_IN = 3600
      # 该主题无 muse 账号时默认创建任务的平台（除 facebook 外四个平台）
      DEFAULT_PLATFORMS = %w[twitter youtube instagram tiktok].freeze

      # POST /api/v1/muse/upload_signature
      # 入参：filename 可选（用于提取扩展名生成 key）
      def upload_signature
        return render_error(msg: 'OSS 凭证未配置') unless oss_credentials_configured?

        filename = params[:filename].to_s.strip
        ext = filename.present? ? File.extname(filename) : ''
        key = "#{SecureRandom.uuid}#{ext}"

        access_key_id = ENV['ALIYUN_ACCESS_KEY_ID']
        access_key_secret = ENV['ALIYUN_ACCESS_KEY_SECRET']

        sig = generate_post_object_signature(
          BUCKET, key, access_key_id, access_key_secret,
          policy_expires_in: POLICY_EXPIRES_IN, max_size: MAX_SIZE
        )

        render_success(data: {
          bucket: BUCKET,
          key: key,
          endpoint: "https://#{BUCKET}.oss-cn-hangzhou.aliyuncs.com",
          accessKeyId: access_key_id,
          policy: sig[:policy],
          signature: sig[:signature],
          expire: sig[:expire]
        })
      end

      # POST /api/v1/muse
      # 入参：
      #   theme       主题名称（必填，须已存在于 Theme 表）
      #   media_url   视频 URL（必填）
      #   title       发布标题（可选）
      #   description 视频描述（可选）
      def create
        theme = params[:theme].to_s.strip
        media_url = params[:media_url].to_s.strip
        title = params[:title].to_s.strip
        description = params[:description].to_s

        return render_error(msg: 'theme 必填') if theme.blank?
        return render_error(msg: 'media_url 必填') if media_url.blank?
        return render_error(msg: "主题不存在：#{theme}") unless Theme.find_by(name: theme)

        platforms = resolve_platforms(theme)
        tasks = []
        ActiveRecord::Base.transaction do
          platforms.each do |platform|
            tasks << MuseTask.create!(
              theme: theme,
              media_url: media_url,
              title: title.presence,
              description: description.presence,
              platform: platform,
              status: :pending
            )
          end
        end

        render_success(data: {
          created_count: tasks.size,
          task_ids: tasks.map(&:id),
          platforms: platforms
        })
      end

      private

      # 按主题在 muse 模式下有正常账号的平台建任务；无账号则默认除 facebook 外四平台
      def resolve_platforms(theme)
        allowed = Account.active_platforms_for(theme: theme, work_type: WorkMode.for_model(MuseTask).name)
        allowed.present? ? allowed : DEFAULT_PLATFORMS
      end
    end
  end
end
