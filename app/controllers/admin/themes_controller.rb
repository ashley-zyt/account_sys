class Admin::ThemesController < Admin::BaseController
  before_action :set_theme, only: [:edit, :update, :destroy]

  def index
    @q = Theme.ransack(params[:q])
    @themes = @q.result(distinct: true).order(created_at: :desc).page(params[:page]).per(10)
    @theme = Theme.new
    @domains = Domain.order(:name)
  end

  def edit
  end

  def create
    @theme = Theme.new(theme_params)
    apply_domain(@theme)

    respond_to do |format|
      if @theme.save
        format.html { redirect_to admin_themes_path, notice: '主题创建成功' }
        format.json { render json: { success: true, message: '主题创建成功' } }
      else
        format.html { redirect_to admin_themes_path, alert: @theme.errors.full_messages.join(', ') }
        format.json { render json: { success: false, message: @theme.errors.full_messages.join(', ') }, status: :unprocessable_entity }
      end
    end
  end

  def update
    apply_domain(@theme)

    respond_to do |format|
      if @theme.update(theme_params)
        format.html { redirect_to admin_themes_path, notice: '主题更新成功' }
        format.json { render json: { success: true, message: '主题更新成功' } }
      else
        format.html { redirect_to admin_themes_path, alert: @theme.errors.full_messages.join(', ') }
        format.json { render json: { success: false, message: @theme.errors.full_messages.join(', ') }, status: :unprocessable_entity }
      end
    end
  end

  def destroy
    @theme.destroy
    redirect_to admin_themes_path, notice: '主题删除成功'
  end

  # 对标账号储备：独立页面，集中展示/维护各主题的搬运对标账号
  def source_accounts
    # 有对标账号的排前面，其余按名称排序
    @themes = Theme.order(Arel.sql("(source_accounts IS NULL OR source_accounts = '') ASC, name ASC"))
    @pending_counts = MoveVideo.pending_download.group(:theme).count
    @collection_status = collection_status_by_theme(@themes)
  end

  def edit_source_accounts
    @theme = Theme.find(params[:id])
    render layout: false
  end

  def update_source_accounts
    @theme = Theme.find(params[:id])
    if @theme.update(source_accounts_param)
      respond_to do |format|
        format.html { redirect_to source_accounts_admin_themes_path, notice: '对标账号已更新' }
        format.json { render json: { success: true, message: '对标账号已更新' } }
      end
    else
      respond_to do |format|
        format.html { redirect_to source_accounts_admin_themes_path, alert: @theme.errors.full_messages.join(', ') }
        format.json { render json: { success: false, message: @theme.errors.full_messages.join(', ') }, status: :unprocessable_entity }
      end
    end
  end

  def new_modal
    @theme = Theme.new
    @domains = Domain.order(:name)
    render layout: false
  end

  def edit_modal
    @theme = Theme.find(params[:id])
    @domains = Domain.order(:name)
    render layout: false
  end

  private

  # 每个主题的对标账号采集状态：已采集 = 该链接在 move_videos.source_account_url 里出现过。
  # @return [Hash] { theme_id => { statuses: [{url:, collected:}], collected:, uncollected: } }
  def collection_status_by_theme(themes)
    collected_set = {}
    MoveVideo.where.not(source_account_url: [nil, ''])
             .distinct
             .pluck(:source_account_url)
             .each { |url| collected_set[url] = true }

    result = {}
    themes.each do |theme|
      urls = theme.source_accounts_array
      next if urls.empty?
      statuses = urls.map { |url| { url: url, collected: collected_set.key?(url) } }
      collected = statuses.count { |s| s[:collected] }
      result[theme.id] = {
        statuses: statuses,
        collected: collected,
        uncollected: urls.size - collected
      }
    end
    result
  end

  def set_theme
    @theme = Theme.find(params[:id])
  end

  def theme_params
    params.require(:theme).permit(:name, :oss_directory, :titles, :prompts, :remark)
  end

  def source_accounts_param
    params.require(:theme).permit(:source_accounts)
  end

  # 领域：combobox 提交名称，同名去重、不存在则创建
  def apply_domain(theme)
    name = params.dig(:theme, :domain_name).to_s.strip
    theme.domain_id = name.present? ? Domain.find_or_create_by_name(name)&.id : nil
  end
end
