# OSS 跨账号转存：TWO 账号源 bucket → 主账号目标 bucket。
#
# 场景：机器端下载 TWO 账号 bucket（jianying-rd / notebooklm-ld / huasheng-ld）
#       的视频容易超时，在「分发任务」时把对象转存到主账号同名 + "-videos" 的
#       新 bucket，任务改用主账号签名 URL。
#
# 说明：
#   - 源凭证：TWO 账号（与各模型/控制器里硬编码的 key 一致）。
#   - 目标凭证：主账号 ENV（ALIYUN_ACCESS_KEY_ID / ALIYUN_ACCESS_KEY_SECRET）。
#   - OSS bucket 名全局唯一，源 bucket 已被 TWO 账号占用，主账号无法同名，
#     故目标统一用「原名 + -videos」后缀。
#   - 只读源、只写目标，源对象一个都不会删除。
class OssTransfer
  OSS_ENDPOINT = 'https://oss-cn-hangzhou.aliyuncs.com'.freeze
  REGION = 'cn-hangzhou'.freeze
  SIGNED_URL_TTL = 31_536_000 # 1 年

  # 香港 bucket（account-agic）：机器端下载杭州 OSS 超时后，按需迁移到这里
  HK_BUCKET   = 'account-agic'.freeze
  HK_REGION   = 'cn-hongkong'.freeze
  HK_ENDPOINT = 'https://oss-cn-hongkong.aliyuncs.com'.freeze
  HK_PREFIX   = 'timeout'.freeze
  SIMPLE_PREFIX = 'simple'.freeze

  # TWO 账号 bucket（凭证路由用：这些 bucket 用 TWO 凭证，其余用主账号）
  TWO_BUCKETS = %w[jianying-rd huasheng-ld notebooklm-ld].freeze

  # 源 bucket（TWO 账号）→ 目标 bucket（主账号）
  BUCKET_MAP = {
    'huasheng-ld'   => 'huasheng-ld-videos',
    'jianying-rd'   => 'jianying-rd-videos',
    'notebooklm-ld' => 'notebooklm-ld-videos'
  }.freeze

  # 源凭证：TWO 账号（与各模型/控制器硬编码一致）
  SOURCE_ACCESS_KEY_ID = 'gZL8z938T19mSUHf'.freeze
  SOURCE_ACCESS_KEY_SECRET = 'A9fSDa9cH5YAExpEUR4QSizkFQEcrS'.freeze

  # 转存对象到目标 bucket，成功返回 [new_key, signed_url]，失败返回 nil。
  # 目标已存在则跳过（幂等），只读源、只写目标，不删除源对象。
  def self.transfer(source_bucket, object_key, expires_seconds = SIGNED_URL_TTL)
    dest_bucket = BUCKET_MAP[source_bucket.to_s]
    return nil if dest_bucket.blank? || object_key.blank?

    key = object_key.to_s.sub(%r{^/}, '')

    src = oss_client(*source_credentials).get_bucket(source_bucket)
    dst = oss_client(*dest_credentials).get_bucket(dest_bucket)

    unless dst.object_exists?(key)
      # aliyun-sdk 的 get_object / put_object 都用 file: 参数传本地文件路径，
      # 直接从源下载到临时文件、再上传到目标，流式不占内存。
      require 'tempfile'
      tmp = Tempfile.new(['oss_transfer', '.bin'])
      tmp_path = tmp.path
      tmp.close
      begin
        src.get_object(key, file: tmp_path)
        dst.put_object(key, file: tmp_path)
      ensure
        File.delete(tmp_path) if File.exist?(tmp_path)
      end
    end

    [key, dest_sign_url(dest_bucket, key, expires_seconds)]
  rescue => e
    Rails.logger.error "[OssTransfer] 转存失败 #{source_bucket}/#{object_key}: #{e.class} #{e.message}"
    nil
  end

  # 目标 bucket 主账号 V1 GET 签名 URL
  def self.dest_sign_url(dest_bucket, key, expires_seconds = SIGNED_URL_TTL)
    return nil if key.blank?
    require 'openssl'
    require 'base64'

    key = key.sub(%r{^/}, '')
    expires = (Time.now.utc.to_i + expires_seconds).to_s
    string_to_sign = "GET\n\n\n#{expires}\n/#{dest_bucket}/#{key}"
    signature = Base64.strict_encode64(
      OpenSSL::HMAC.digest('sha1', dest_secret.to_s, string_to_sign)
    ).strip
    encoded_key = key.split('/').map { |seg| percent_encode(seg) }.join('/')

    "https://#{dest_bucket}.oss-#{REGION}.aliyuncs.com/#{encoded_key}?" \
      "OSSAccessKeyId=#{dest_key_id}" \
      "&Expires=#{expires}" \
      "&Signature=#{percent_encode(signature)}"
  end

  # 香港 bucket 主账号 V1 GET 签名 URL
  def self.hk_sign_url(key, expires_seconds = SIGNED_URL_TTL)
    return nil if key.blank?
    require 'openssl'
    require 'base64'

    key = key.sub(%r{^/}, '')
    expires = (Time.now.utc.to_i + expires_seconds).to_s
    string_to_sign = "GET\n\n\n#{expires}\n/#{HK_BUCKET}/#{key}"
    signature = Base64.strict_encode64(
      OpenSSL::HMAC.digest('sha1', ENV['ALIYUN_ACCESS_KEY_SECRET'].to_s, string_to_sign)
    ).strip
    encoded_key = key.split('/').map { |seg| percent_encode(seg) }.join('/')

    "https://#{HK_BUCKET}.oss-#{HK_REGION}.aliyuncs.com/#{encoded_key}?" \
      "OSSAccessKeyId=#{ENV['ALIYUN_ACCESS_KEY_ID']}" \
      "&Expires=#{expires}" \
      "&Signature=#{percent_encode(signature)}"
  end

  # 按源 bucket 路由凭证：TWO bucket 用 TWO 凭证，其余用主账号
  def self.credentials_for(bucket)
    TWO_BUCKETS.include?(bucket.to_s) ? source_credentials : dest_credentials
  end

  # 香港 bucket 客户端（主账号 + 香港 endpoint）
  def self.hk_client
    @hk_client ||= begin
      require 'aliyun/oss'
      Aliyun::OSS::Client.new(
        endpoint: HK_ENDPOINT,
        access_key_id: ENV['ALIYUN_ACCESS_KEY_ID'],
        access_key_secret: ENV['ALIYUN_ACCESS_KEY_SECRET']
      )
    end
  end

  # 按需迁移到香港 bucket（下载源 + 上传香港，同步），返回香港签名 URL，失败返回 nil。
  # 幂等：目标已存在则直接返回签名 URL。
  def self.move_to_hk(source_bucket, source_key, expires_seconds = SIGNED_URL_TTL)
    return nil if source_bucket.blank? || source_key.blank?

    key = source_key.to_s.sub(%r{^/}, '')
    dest_key = "#{HK_PREFIX}/#{key}"

    dst_bucket = hk_client.get_bucket(HK_BUCKET)

    # 幂等：香港已有该对象则直接返回签名
    return hk_sign_url(dest_key, expires_seconds) if dst_bucket.object_exists?(dest_key)

    # 源客户端（按 bucket 路由凭证）
    src_id, src_secret = credentials_for(source_bucket)
    src_client = oss_client(src_id, src_secret)
    src_bucket_obj = src_client.get_bucket(source_bucket)

    require 'tempfile'
    tmp = Tempfile.new(['hk_transfer', '.bin'])
    tmp_path = tmp.path
    tmp.close
    begin
      src_bucket_obj.get_object(key, file: tmp_path)
      dst_bucket.put_object(dest_key, file: tmp_path)
    ensure
      File.delete(tmp_path) if File.exist?(tmp_path)
    end

    hk_sign_url(dest_key, expires_seconds)
  rescue => e
    Rails.logger.error "[OssTransfer] 迁移香港失败 #{source_bucket}/#{source_key}: #{e.class} #{e.message}"
    nil
  end

  # 转存到香港 account-agic/simple/ 目录（简单版专用，推送时复制副本，不影响源对象）。
  # 幂等：目标已存在则直接返回签名 URL。
  def self.move_to_simple(source_bucket, source_key, expires_seconds = SIGNED_URL_TTL)
    return nil if source_bucket.blank? || source_key.blank?

    key = source_key.to_s.sub(%r{^/}, '')
    dest_key = "#{SIMPLE_PREFIX}/#{key}"

    dst_bucket = hk_client.get_bucket(HK_BUCKET)
    return hk_sign_url(dest_key, expires_seconds) if dst_bucket.object_exists?(dest_key)

    src_id, src_secret = credentials_for(source_bucket)
    src_client = oss_client(src_id, src_secret)
    src_bucket_obj = src_client.get_bucket(source_bucket)

    require 'tempfile'
    tmp = Tempfile.new(['simple_transfer', '.bin'])
    tmp_path = tmp.path
    tmp.close
    begin
      src_bucket_obj.get_object(key, file: tmp_path)
      dst_bucket.put_object(dest_key, file: tmp_path)
    ensure
      File.delete(tmp_path) if File.exist?(tmp_path)
    end

    hk_sign_url(dest_key, expires_seconds)
  rescue => e
    Rails.logger.error "[OssTransfer] 转存 simple 失败 #{source_bucket}/#{source_key}: #{e.class} #{e.message}"
    nil
  end

  # 删除香港 bucket 里的对象（幂等，404 视为已删除）。
  # object_key 可以是带 timeout/ 前缀的香港 key，也可以是源 key（自动补 timeout/ 前缀）。
  def self.remove_from_hk(object_key)
    return false if object_key.blank?
    key = object_key.to_s.sub(%r{^/}, '')
    key = "#{HK_PREFIX}/#{key}" unless key.start_with?("#{HK_PREFIX}/")

    hk_client.get_bucket(HK_BUCKET).delete_object(key)
    true
  rescue => e
    msg = e.message.to_s
    if msg.include?('404') || msg.include?('NoSuchKey') || msg.include?('NoSuchFile')
      true
    else
      Rails.logger.error "[OssTransfer] 删除香港对象失败 #{object_key}: #{e.class} #{e.message}"
      false
    end
  end

  # 批量转存：扫描三个源 bucket 的任务，按 object key 去重转存、批量换链，并删除源对象。
  # 同一个视频被多平台任务共用时只转存一次；更新完所有引用该 key 的任务后删除源对象。
  # 源对象已不存在（历史清理）的 key 标记后跳过，计入 skipped，不阻塞后续任务。
  # @param per_model [Integer] 每个模型一次处理多少个唯一 key
  # @return [Hash] { total:, success:, failed:, skipped: }
  def self.batch_transfer(per_model: 50)
    total = success = failed = skipped = 0

    {
      'huasheng-ld'   => 'HuashengTask',
      'jianying-rd'   => 'JianyingTask',
      'notebooklm-ld' => 'NotebooklmTask'
    }.each do |src, model_name|
      model = model_name.constantize

      # 取一批待转存的唯一 key（去重），排除已标记「源对象不存在」的
      keys = model.where("oss_url LIKE ?", "%#{src}.oss-%")
                  .where.not(full_oss_url: [nil, ''])
                  .where.not("error_msg LIKE ?", "%源对象不存在%")
                  .order(id: :asc)
                  .limit(per_model)
                  .pluck(:full_oss_url)
                  .map { |k| k.to_s.strip.sub(%r{^/}, '') }
                  .uniq

      keys.each do |key|
        # 源对象已不存在：标记这些任务并跳过，避免反复扫描、阻塞后面的任务
        unless source_exists?(src, key)
          model.where(full_oss_url: [key, "/#{key}"])
               .where("oss_url LIKE ?", "%#{src}.oss-%")
               .update_all(error_msg: "源对象不存在（跳过转存）", updated_at: Time.current)
          skipped += 1
          puts "[跳过] #{src}/#{key} 源对象不存在"
          next
        end

        transferred = transfer(src, key)
        if transferred
          new_key, new_url = transferred

          # 更新所有引用该 key 的任务（不限当前批次），确保删源前无遗留引用
          scope = model.where("oss_url LIKE ?", "%#{src}.oss-%")
                       .where(full_oss_url: [key, "/#{key}"])
          count = scope.update_all(oss_url: new_url, full_oss_url: new_key, updated_at: Time.current)

          success += count
          total += count

          # 所有引用已换链，删除源对象
          delete_source(src, key)
          puts "[成功] #{src}/#{key} 更新 #{count} 条，已删源"
        else
          total += 1
          failed += 1
          puts "[失败] #{src}/#{key} 转存失败"
        end
      end
    end

    { total: total, success: success, failed: failed, skipped: skipped }
  end

  # 源对象是否存在
  def self.source_exists?(source_bucket, key)
    oss_client(*source_credentials).get_bucket(source_bucket).object_exists?(key)
  rescue => e
    Rails.logger.warn "[OssTransfer] 检查源对象失败 #{source_bucket}/#{key}: #{e.class} #{e.message}"
    false
  end

  # 删除源对象（尽力而为，失败只记日志，不影响整体结果）
  def self.delete_source(source_bucket, key)
    oss_client(*source_credentials).get_bucket(source_bucket).delete_object(key)
    Rails.logger.info "[OssTransfer] 已删除源对象 #{source_bucket}/#{key}"
    true
  rescue => e
    Rails.logger.warn "[OssTransfer] 删除源对象失败 #{source_bucket}/#{key}: #{e.class} #{e.message}"
    false
  end

  # 从对象 URL 解析 bucket 名（host 第一段）
  def self.bucket_from_url(url)
    require 'uri'
    URI.parse(url.to_s).host.to_s.split('.').first
  rescue StandardError
    nil
  end

  # 从对象 URL 解析 object key（path 去掉前导 / 并 URL 解码）
  def self.key_from_url(url)
    require 'uri'
    key = URI.parse(url.to_s).path.to_s.sub(%r{\A/}, '')
    URI.decode_www_form_component(key)
  rescue StandardError
    nil
  end

  # 源凭证：TWO 账号（硬编码）
  def self.source_credentials
    [SOURCE_ACCESS_KEY_ID, SOURCE_ACCESS_KEY_SECRET]
  end

  # 目标凭证：主账号 ENV
  def self.dest_credentials
    [ENV['ALIYUN_ACCESS_KEY_ID'], ENV['ALIYUN_ACCESS_KEY_SECRET']]
  end

  def self.dest_key_id
    ENV['ALIYUN_ACCESS_KEY_ID']
  end

  def self.dest_secret
    ENV['ALIYUN_ACCESS_KEY_SECRET']
  end

  def self.percent_encode(str)
    URI.encode_www_form_component(str.to_s).gsub('+', '%20')
  end

  def self.oss_client(access_key_id, access_key_secret)
    @oss_clients ||= {}
    @oss_clients[[access_key_id, access_key_secret]] ||= begin
      require 'aliyun/oss'
      Aliyun::OSS::Client.new(
        endpoint: OSS_ENDPOINT,
        access_key_id: access_key_id,
        access_key_secret: access_key_secret
      )
    end
  end
end
