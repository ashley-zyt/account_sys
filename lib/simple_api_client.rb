# 简单版 API 客户端（登录 + 推送）
class SimpleApiClient
  class << self
    def base_url
      ENV['SIMPLE_BASE_URL'].to_s.chomp('/')
    end

    # 登录简单版获取 Bearer token
    def login
      email = ENV['SIMPLE_EMAIL'].to_s
      password = ENV['SIMPLE_PASSWORD'].to_s
      return nil if email.blank? || password.blank?

      resp = RestClient.post(
        "#{base_url}/api/v1/auth/login",
        { email: email, password: password }.to_json,
        'Content-Type' => 'application/json', 'Accept' => 'application/json'
      )
      data = JSON.parse(resp.body.to_s) rescue {}
      data.dig('data', 'token')
    rescue => e
      Rails.logger.error "[SimpleApi] 登录简单版失败: #{e.message}"
      nil
    end

    # 推送资源到简单版
    def post(token, path, payload)
      headers = {
        'Content-Type' => 'application/json',
        'Accept' => 'application/json'
      }
      headers['Authorization'] = "Bearer #{token}" if token.present?

      resp = RestClient.post("#{base_url}#{path}", payload.to_json, headers)
      { code: resp.code, body: (JSON.parse(resp.body.to_s) rescue {}), raw: resp.body.to_s }
    rescue RestClient::ExceptionWithResponse => e
      { code: e.response&.code.to_i, body: {}, raw: e.response&.body.to_s.presence || e.message }
    rescue => e
      { code: 0, body: {}, raw: e.message }
    end
  end
end
