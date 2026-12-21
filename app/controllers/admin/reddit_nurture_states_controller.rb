class Admin::RedditNurtureStatesController < Admin::BaseController
  def index
    @q = RedditNurtureState.ransack(params[:q])
    @states = @q.result.includes(:browser).order(updated_at: :desc).page(params[:page])
  end

  def show
    @state = RedditNurtureState.find(params[:id])
    @logs = @state.reddit_nurture_logs.order(executed_at: :desc).page(params[:page])
  end
end
