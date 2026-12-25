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
end
