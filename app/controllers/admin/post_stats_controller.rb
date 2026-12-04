class Admin::PostStatsController < Admin::BaseController
  def index
    @q = PostStat.ransack(params[:q])
    
    sort_column = params[:sort] || 'post_date'
    sort_direction = params[:direction] || 'desc'
    
    @post_stats = @q.result(distinct: true)
                   .includes(account: :browser)
                   .order(sort_column => sort_direction)
                   .page(params[:page])
                   .per(15)
    # 工作模式选项：[[显示文本, 数字值], ...]
    @work_types = Account.work_types.map { |k, v| [k, v] }
    # 平台选项：[[显示文本, 数字值], ...]
    @platforms = Account.platforms.map { |k, v| [k, v] }
    # 发布渠道选项（实际发布渠道）：[[显示文本, 数字值], ...]
    @publish_channels = [
      ['浏览器模拟（ag_center）', 0],
      ['postforme', 1],
      ['x_api（X API）', 2],
      ['postpeer', 3]
    ]
    # 主题选项：去重、排序后的账号主题列表
    @themes = Account.distinct.pluck(:theme).compact.reject(&:blank?).sort.map { |t| [t, t] }
    # 指纹浏览器选项：[[浏览器名称, id], ...]
    @browsers = Browser.order(:profile_name).map { |b| [b.profile_name.presence || "浏览器##{b.id}", b.id] }
    # 运营人员选项
    @operators = Account::OPERATORS.map { |o| [o, o] }
    
    @current_sort = sort_column
    @current_direction = sort_direction
  end

  # 发文数据趋势分析页面
  def trends
    params[:q] ||= {}
    unless params[:q][:post_date_gteq].present? && params[:q][:post_date_lteq].present?
      params[:q][:post_date_gteq] = (Date.today - 30).strftime('%Y-%m-%d')
      params[:q][:post_date_lteq] = Date.today.strftime('%Y-%m-%d')
    end
    @q = PostStat.ransack(params[:q])
    base_scope = @q.result(distinct: true).joins(:account)

    # 1) 汇总统计
    @summary = {
      views:   base_scope.sum(:views_count),
      likes:   base_scope.sum(:likes_count),
      comments: base_scope.sum(:comments_count),
      shares:  base_scope.sum(:shares_count)
    }

    # 2) 趋势数据：按日期 + 平台分组聚合（预加载4个指标）
    # 将 [date, platform] => sum 格式化为 { "date,platform" => sum } 方便前端解析
    @trend_views = base_scope.group('post_stats.post_date', 'accounts.platform').sum(:views_count).map { |k, v| ["#{k[0]},#{k[1]}", v] }.to_h
    @trend_likes = base_scope.group('post_stats.post_date', 'accounts.platform').sum(:likes_count).map { |k, v| ["#{k[0]},#{k[1]}", v] }.to_h
    @trend_comments = base_scope.group('post_stats.post_date', 'accounts.platform').sum(:comments_count).map { |k, v| ["#{k[0]},#{k[1]}", v] }.to_h
    @trend_shares = base_scope.group('post_stats.post_date', 'accounts.platform').sum(:shares_count).map { |k, v| ["#{k[0]},#{k[1]}", v] }.to_h

    # 3) 按工作模式分组的趋势数据
    @work_type_views = base_scope.group('post_stats.post_date', 'accounts.work_type').sum(:views_count).map { |k, v| ["#{k[0]},#{k[1]}", v] }.to_h
    @work_type_likes = base_scope.group('post_stats.post_date', 'accounts.work_type').sum(:likes_count).map { |k, v| ["#{k[0]},#{k[1]}", v] }.to_h
    @work_type_comments = base_scope.group('post_stats.post_date', 'accounts.work_type').sum(:comments_count).map { |k, v| ["#{k[0]},#{k[1]}", v] }.to_h
    @work_type_shares = base_scope.group('post_stats.post_date', 'accounts.work_type').sum(:shares_count).map { |k, v| ["#{k[0]},#{k[1]}", v] }.to_h

    # 3) 明细表格（复用 index 逻辑）
    sort_column = params[:sort] || 'post_date'
    sort_direction = params[:direction] || 'desc'
    @post_stats = @q.result(distinct: true)
                   .includes(:account)
                   .order(sort_column => sort_direction)
                   .page(params[:page])
                   .per(15)

    # 4) 各平台浏览量前十的账号
    @top_accounts_by_platform = {}
    platforms = base_scope.distinct.pluck('accounts.platform')
    platforms.each do |platform|
      platform_scope = @q.result.joins(:account).where(accounts: { platform: platform })
      top_accounts = platform_scope.group('accounts.id')
                                   .select(
                                     'accounts.id',
                                     'accounts.theme',
                                     'accounts.work_type',
                                     'accounts.account_name',
                                     'accounts.source_url',
                                     'accounts.platform',
                                     'COUNT(post_stats.id) as total_posts',
                                     'SUM(post_stats.views_count) as total_views',
                                     'SUM(post_stats.likes_count) as total_likes',
                                     'SUM(post_stats.comments_count) as total_comments',
                                     'SUM(post_stats.shares_count) as total_shares'
                                   )
                                   .order('total_views DESC')
                                   .limit(10)
      @top_accounts_by_platform[platform] = top_accounts
    end

    # 筛选选项
    @work_types = Account.work_types.map { |k, v| [k, v] }
    @platforms = Account.platforms.map { |k, v| [k, v] }
    @current_sort = sort_column
    @current_direction = sort_direction
  end

  # 导出当前筛选结果为 CSV
  def export
    require 'csv'
    
    @q = PostStat.ransack(params[:q])
    
    sort_column = params[:sort] || 'post_date'
    sort_direction = params[:direction] || 'desc'
    
    post_stats = @q.result(distinct: true)
                   .includes(account: :browser)
                   .order(sort_column => sort_direction)
    
    # 生成 CSV 文件名
    filename = "发文数据统计_#{Time.now.strftime("%Y%m%d_%H%M%S")}.csv"
    
    # 设置响应头
    response.headers['Content-Type'] = 'text/csv; charset=utf-8'
    response.headers['Content-Disposition'] = "attachment; filename=#{filename}"
    
    # 生成 CSV 内容
    csv_data = CSV.generate(encoding: 'utf-8') do |csv|
      # 表头
      csv << ['账号ID', '账号主题', '平台', '工作模式', '浏览器名称', '账号链接', '发文日期', '发文链接', '点赞数', '转发数', '评论数', '浏览数', '数据更新时间', '运营人员']
      
      # 数据行
      post_stats.each do |stat|
        csv << [
          stat.account&.id || '-',
          stat.account&.theme || '-',
          stat.account&.platform || '-',
          stat.account&.work_type || '-',
          stat.account&.browser&.profile_name || '-',
          stat.account&.source_url || '-',
          stat.post_date&.strftime('%Y-%m-%d') || '-',
          stat.url || '-',
          stat.likes_count || 0,
          stat.shares_count || 0,
          stat.comments_count || 0,
          stat.views_count || 0,
          stat.data_updated_at&.strftime('%Y-%m-%d %H:%M') || '-',
          case stat.account&.work_type
          when "人工运营" then stat.account&.operator || "-"
          # 其它模式直接显示工作模式名（视频搬运/Grok/agent/coze 等），避免被误标为「视频搬运」
          else stat.account&.work_type.presence || "-"
          end
        ]
      end
    end
    
    # 添加 UTF-8 BOM，使 Excel 正确识别中文
    csv_data = "\xEF\xBB\xBF" + csv_data
    
    render plain: csv_data
  end
end