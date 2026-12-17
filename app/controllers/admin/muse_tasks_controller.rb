class Admin::MuseTasksController < Admin::BaseController
  include TaskExecutable
  before_action :set_muse_task, only: [:show, :destroy]

  def index
    @q = MuseTask.ransack(params[:q])
    @muse_tasks = @q.result(distinct: true)
                    .order(created_at: :desc)
                    .page(params[:page])
                    .per(20)
  end

  def show
    # media_url 存的是 OSS key（路径），展示时动态解析成带签名的可访问 URL
    @video_url = XPublisher.resolve_media_url(@muse_task.media_url, nil)
  end

  def destroy
    if @muse_task.pending?
      @muse_task.destroy
      redirect_to admin_muse_tasks_path, notice: "任务删除成功"
    else
      redirect_to admin_muse_tasks_path, alert: "仅待分配状态的任务可以删除"
    end
  end

  def batch_destroy
    ids = params[:task_ids]
    if ids.blank?
      redirect_to admin_muse_tasks_path, alert: "请选择要删除的任务"
      return
    end

    ids = ids.is_a?(Array) ? ids : ids.split(",")
    tasks = MuseTask.where(id: ids)

    success_count = 0
    fail_count = 0
    tasks.each do |task|
      if task.pending?
        task.destroy
        success_count += 1
      else
        fail_count += 1
      end
    end

    notice = "批量删除完成：成功 #{success_count} 条"
    notice += "，#{fail_count} 条非待分配状态无法删除" if fail_count > 0
    redirect_to admin_muse_tasks_path, notice: notice
  end

  private

  def task_model_class
    MuseTask
  end

  def set_muse_task
    @muse_task = MuseTask.find(params[:id])
  end
end
