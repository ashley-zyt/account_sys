module Api
  module V1
    # 通用资源导入接口：按 mode（工作模式 key）动态确定资源队列，上传视频（传 URL）储备资源。
    # 后续新增「上传型」资源队列时，只需在 work_modes.yml 里配 importable: true，无需再单独写接口。
    # 上传的文件统一存到香港 account-agic/external/（与外部资源、直发一致）。
    #
    # 接口：
    #   POST /api/v1/resources                    上传视频（mode + theme + media_url + title/description）
    #   POST /api/v1/resources/upload_signature   OSS 直传凭证（mode + filename）
    class ResourceImportsController < BaseController
      include OssSignedUrl

      # 上传型资源统一存到香港 account-agic/external/
      EXTERNAL_BUCKET = 'account-agic'.freeze
      EXTERNAL_PREFIX = 'external/'.freeze
      MAX_SIZE = 500 * 1024 * 1024
      POLICY_EXPIRES_IN = 3600
      # 该主题无对应工作模式账号时默认创建任务的平台（除 facebook 外四个平台）
      DEFAULT_PLATFORMS = %w[twitter youtube instagram tiktok].freeze

      # POST /api/v1/resources/upload_signature
      # 入参：mode（工作模式 key，必填，用于确定 OSS bucket）+ filename（可选）
      def upload_signature
        mode = resolve_mode
        return if performed?

        return render_error(msg: 'OSS 凭证未配置') unless oss_credentials_configured?

        filename = params[:filename].to_s.strip
        ext = filename.present? ? File.extname(filename) : ''
        key = "#{EXTERNAL_PREFIX}#{SecureRandom.uuid}#{ext}"

        sig = generate_post_object_signature(
          EXTERNAL_BUCKET, key, ENV['ALIYUN_ACCESS_KEY_ID'], ENV['ALIYUN_ACCESS_KEY_SECRET'],
          policy_expires_in: POLICY_EXPIRES_IN, max_size: MAX_SIZE
        )

        render_success(data: {
          bucket: EXTERNAL_BUCKET,
          key: key,
          endpoint: "https://#{EXTERNAL_BUCKET}.oss-cn-hongkong.aliyuncs.com",
          accessKeyId: ENV['ALIYUN_ACCESS_KEY_ID'],
          policy: sig[:policy],
          signature: sig[:signature],
          expire: sig[:expire]
        })
      end

      # POST /api/v1/resources
      # 入参：mode（工作模式 key，必填）+ theme + media_url + title/description
      def create
        mode = resolve_mode
        return if performed?

        task_model = mode.task_model_class

        theme = params[:theme].to_s.strip
        media_key = extract_media_key(params[:media_url])
        title = params[:title].to_s.strip
        description = params[:description].to_s
        platform = params[:platform].to_s.strip

        return render_error(msg: 'theme 必填') if theme.blank?
        return render_error(msg: 'media_url 必填') if media_key.blank?
        return render_error(msg: "主题不存在：#{theme}") unless Theme.find_by(name: theme)

        platforms = resolve_platforms(mode, theme, platform)
        return if performed?

        # 标题长度按平台校验：指定 youtube 时单独限 100，其余限 280
        title_limit = platform == 'youtube' ? 100 : 280
        return render_error(msg: "title 不能超过 #{title_limit} 字符") if title.length > title_limit
        return render_error(msg: 'description 不能超过 5000 字符') if description.length > 5000
        tasks = []
        ActiveRecord::Base.transaction do
          platforms.each do |platform|
            tasks << task_model.create!(
              theme: theme,
              media_url: media_key,
              title: title.presence,
              description: description.presence,
              platform: platform,
              status: :pending
            )
          end
        end

        render_success(data: {
          mode: mode.key,
          created_count: tasks.size,
          task_ids: tasks.map(&:id),
          platforms: platforms
        })
      end

      private

      # 只存 OSS key（路径）：传完整 URL 时提取路径部分，传 key 则原样返回，
      # 发布时再动态生成签名 URL，避免存储的完整链接过期。
      def extract_media_key(value)
        v = value.to_s.strip
        return v unless v.include?('://')

        path = URI.parse(v).path.to_s
        path.start_with?('/') ? path[1..-1] : path
      rescue URI::InvalidURIError
        v
      end

      # 解析并校验 mode（工作模式 key），返回 WorkMode；不支持导入则报错
      def resolve_mode
        mode_key = params[:mode].to_s.strip
        if mode_key.blank?
          render_error(msg: 'mode 必填（工作模式 key，如 muse）')
          return nil
        end

        mode = WorkMode.find(mode_key)
        if mode.nil?
          render_error(msg: "资源队列不存在：#{mode_key}")
          return nil
        end
        unless mode.importable
          render_error(msg: "该资源队列不支持导入：#{mode_key}")
          return nil
        end
        mode
      end

      # 平台：指定 platform 时只创建该平台一条；否则按主题在该工作模式下有正常账号的平台，
      # 无账号则默认除 facebook 外四平台
      def resolve_platforms(mode, theme, platform = nil)
        if platform.present?
          return [platform] if valid_platform?(platform)
          render_error(msg: "不支持的平台：#{platform}")
          return []
        end

        allowed = Account.active_platforms_for(theme: theme, work_type: mode.name)
        allowed.present? ? allowed : DEFAULT_PLATFORMS
      end

      def valid_platform?(platform)
        %w[facebook twitter tiktok youtube instagram].include?(platform)
      end
    end
  end
end
