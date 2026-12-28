class Admin::RedditNurtureStatesController < Admin::BaseController
  def index
    @q = RedditNurtureState.ransack(params[:q])
    @states = @q.result.includes(:browser).order(updated_at: :desc).page(params[:page])
    @stats = RedditNurtureState.statistics
  end

  def show
    @state = RedditNurtureState.find(params[:id])
    @logs = @state.reddit_nurture_logs.order(executed_at: :desc).page(params[:page])
  end

  # 手动触发单个账号的养号/状态检测（异步下发，结果由机器端回调回写）
  def nurture
    @state = RedditNurtureState.find(params[:id])
    if RedditNurtureScheduler.dispatch(@state)
      redirect_to admin_reddit_nurture_states_path, notice: "已触发 #{@state.profile_name} 检测，结果稍后回写"
    else
      redirect_to admin_reddit_nurture_states_path, alert: "#{@state.profile_name} 下发失败，请查看 log/reddit_nurture.log"
    end
  end

  # 手动更新养号状态（养号报错但人工确认没问题/已解决时，改成正常等），并留痕
  def update_status
    @state = RedditNurtureState.find(params[:id])
    new_status = params[:status].to_s

    unless RedditNurtureState::STATUS_STYLES.key?(new_status)
      redirect_to admin_reddit_nurture_state_path(@state), alert: "无效的状态：#{new_status}"
      return
    end

    old_status = @state.status
    @state.update!(status: new_status, last_info: "人工手动更新状态（原：#{old_status.presence || '未知'}）")

    RedditNurtureLog.create!(
      reddit_nurture_state: @state,
      browser_id: @state.browser_id,
      result: new_status,
      info: "人工手动更新状态：#{old_status.presence || '未知'} → #{new_status}",
      machine: 'manual',
      executed_at: Time.current
    )

    redirect_to admin_reddit_nurture_state_path(@state), notice: "已将 #{@state.profile_name} 状态更新为「#{@state.status_label}」"
  end
end
