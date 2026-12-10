# X（Twitter）OAuth 授权完成后 X 重定向回本应用的回调端点。
#
# 授权 URL 的 redirect_uri 配置成本项目公网域名 + /callback（如 https://agweb.juzhiic.com/callback），
# 用户授权成功后 X 跳回 GET /callback?code=xxx&state=xxx，本控制器根据 state 反查发起认证的账号，
# 自动用 code + code_verifier 换 token 完成认证，无需机器端截 code 或人工粘贴 code。
class XAuthCallbackController < ApplicationController
  skip_before_action :verify_authenticity_token

  # GET /callback?code=xxx&state=xxx
  def callback
    code  = params[:code].to_s.strip
    state = params[:state].to_s.strip
    error = params[:error].to_s.strip

    if error.present?
      return render plain: "X 授权被拒绝：#{error}", status: :bad_request
    end

    if code.blank?
      return render plain: '授权失败：未收到授权码 code', status: :bad_request
    end

    xc = XCredential.find_by(state: state)
    account = xc&.account

    if account.nil?
      return render plain: '认证失败：找不到对应的认证请求（state 无效或已过期，请重新发起认证）', status: :not_found
    end

    result = XAuthService.complete_authorization(account, code: code, state: state)
    if result[:success]
      render plain: "X 认证成功！账号：#{account.account_name}（X user_id：#{result[:x_user_id]}）"
    else
      render plain: "认证失败：#{result[:message]}", status: :bad_request
    end
  rescue => e
    Rails.logger.error "[XAuthCallback] 回调处理异常: #{e.message}\n#{e.backtrace.first(5).join("\n")}"
    render plain: "认证异常：#{e.message}", status: :internal_server_error
  end
end
