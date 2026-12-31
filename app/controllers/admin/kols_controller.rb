class Admin::KolsController < Admin::BaseController
  before_action :set_kol, only: [
    :show, :edit, :update, :destroy,
    :activate, :deactivate, :contact_now, :mark_contact_obtained,
    :mark_outcome, :mark_auto_reply, :add_message, :conversation,
    :reply_message, :quick_status
  ]
  before_action :load_dictionaries, only: [:index, :new, :create, :edit, :update, :show]

  def index
    @q = Kol.ransack(params[:q])
    @kols = @q.result(distinct: true)
              .includes(:current_account, :domain, :language, :kol_contacts)
              .order(created_at: :desc)
              .page(params[:page])
              .per(15)
    @status_counts = {}
    Kol.statuses.each_key { |key| @status_counts[key] = Kol.where(status: key).count }
    @variables_incomplete_count = Kol.where(variables_incomplete: true).count
  end

  # 批量导入页（下载模板 + 上传 + 预览）
  def import
  end

  # 下载导入模板（生成 xlsx）
  def import_template
    path = Rails.root.join("tmp", "kol_import_template_#{Process.pid}_#{Time.now.to_i}.xlsx").to_s
    KolImporter.generate_template(path)
    data = File.binread(path)
    File.delete(path) rescue nil
    send_data data, filename: "KOL批量导入模板.xlsx",
                    type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
  end

  # 上传文件并预览（解析 + 校验 + 查重）
  def import_upload
    file = params[:file]
    if file.blank?
      redirect_to import_admin_kols_path, alert: "请选择要上传的 Excel 文件"
      return
    end

    tmp_path = Rails.root.join("tmp", "kol_import_#{Process.pid}_#{Time.now.to_i}.xlsx").to_s
    File.binwrite(tmp_path, file.read)

    begin
      t0 = Time.current
      rows = KolImporter.parse(tmp_path)
      t1 = Time.current
      if rows.empty?
        File.delete(tmp_path) rescue nil
        redirect_to import_admin_kols_path, alert: "文件中没有可解析的数据行（请使用模板填写）"
        return
      end
      result = KolImporter.validate_all(rows)
      t2 = Time.current
      Rails.logger.info "[KolImport] 解析 #{rows.size} 行耗时 #{(t1 - t0).round(2)}s，校验耗时 #{(t2 - t1).round(2)}s（valid=#{result[:valid].size}, invalid=#{result[:invalid].size}）"
      session[:kol_import_file] = tmp_path
      @valid = result[:valid]
      @invalid = result[:invalid]
      render :import
    rescue => e
      File.delete(tmp_path) rescue nil
      Rails.logger.error "[KolImport] 文件解析失败: #{e.message}\n#{e.backtrace.first(5).join("\n")}"
      redirect_to import_admin_kols_path, alert: "文件解析失败: #{e.message}"
    end
  end

  # 确认导入
  def import_confirm
    tmp_path = session[:kol_import_file]
    if tmp_path.blank? || !File.exist?(tmp_path)
      redirect_to import_admin_kols_path, alert: "导入会话已过期，请重新上传"
      return
    end

    import_result = nil
    error = nil
    begin
      rows = KolImporter.parse(tmp_path)
      result = KolImporter.validate_all(rows)
      import_result = KolImporter.import!(result[:valid])
    rescue => e
      error = e.message
    ensure
      File.delete(tmp_path) if File.exist?(tmp_path)
      session.delete(:kol_import_file)
    end

    if error
      redirect_to import_admin_kols_path, alert: "导入失败: #{error}"
    else
      notice = "导入完成：新增 #{import_result[:created]} 个 KOL、#{import_result[:contacts]} 个联系方式"
      notice += "，失败 #{import_result[:failed].size} 条" if import_result[:failed].any?
      redirect_to admin_kols_path, notice: notice
    end
  end

  def show
    @contacts = @kol.kol_contacts.order(priority: :asc, id: :asc)
    @messages = @kol.kol_messages
                    .includes(:account, :kol_contact)
                    .order(Arel.sql("occurred_at IS NULL ASC, occurred_at ASC, id ASC"))
    @accounts = Account.active.order(:platform, :account_name)
    @manual_templates = manual_templates_for(@kol)
  end

  # 列表页抽屉里的跨渠道会话流（无布局，供 fetch 注入）
  def conversation
    @messages = @kol.kol_messages
                    .includes(:account, :kol_contact)
                    .order(Arel.sql("occurred_at IS NULL ASC, occurred_at ASC, id ASC"))

    # 只展示「可发私信」的平台
    @contacts = @kol.kol_contacts.where(messaging_enabled: true).to_a

    # 每个联系方式的最新消息时间
    latest_times = {}
    @messages.each do |m|
      next if m.kol_contact_id.nil?
      t = m.occurred_at || m.created_at
      latest_times[m.kol_contact_id] = t if latest_times[m.kol_contact_id].nil? || t > latest_times[m.kol_contact_id]
    end

    # 有最新消息的排前面（按时间倒序），没消息的按优先级排后面
    @contacts = @contacts.sort_by do |c|
      t = latest_times[c.id]
      [t.nil? ? 1 : 0, t.nil? ? 0 : -t.to_f, c.priority.to_i, c.id]
    end

    # 默认选中：已回复 > 当前正在联系 > 最新消息渠道
    replied_contact = @contacts.find { |c| c.replied? }
    @active_contact_id = replied_contact&.id ||
                         @contacts.find { |c| c.id == @kol.current_contact_id }&.id ||
                         @contacts.first&.id

    # 回复用：全部模板（渲染后的内容 + 缺失变量）+ 回复账号（取「已回复」联系方式的账号）
    @reply_templates = MessageTemplate.order(:id).map do |t|
      {
        id: t.id,
        label: "#{t.scenario_label} · #{t.name}",
        content: t.render_for(@kol).to_s,
        missing: @kol.missing_variables(t.required_variable_keys)
      }
    end
    @reply_contact = replied_contact || @kol.current_contact
    @reply_account = @reply_contact&.last_outgoing_account || @kol.current_account
    @reply_account_usable = reply_account_usable?(@reply_account)
    render layout: false
  end

  def new
    @kol = Kol.new(status: :pending)
    @kol.kol_contacts.build
    @suggested_variables = suggested_variables_for(@kol)
    prepare_variable_data(@kol)
  end

  def create
    @kol = Kol.new(kol_params)
    apply_domain(@kol, params.dig(:kol))
    apply_language(@kol, params.dig(:kol))

    if @kol.save
      notice = finalize_kol(@kol, params[:kol_variables]) || "KOL 已成功录入"
      redirect_to admin_kol_path(@kol), notice: notice
    else
      @kol.kol_contacts.build if @kol.kol_contacts.empty?
      @suggested_variables = suggested_variables_for(@kol)
      prepare_variable_data(@kol)
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    @suggested_variables = suggested_variables_for(@kol)
    prepare_variable_data(@kol)
  end

  def update
    apply_domain(@kol, params.dig(:kol))
    apply_language(@kol, params.dig(:kol))

    if @kol.update(kol_params)
      notice = finalize_kol(@kol, params[:kol_variables]) || "KOL 信息已更新"
      redirect_to admin_kol_path(@kol), notice: notice
    else
      @suggested_variables = suggested_variables_for(@kol)
      prepare_variable_data(@kol)
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @kol.destroy
    redirect_to admin_kols_path, notice: "KOL 已删除"
  end

  # 加入自动化触达队列（Reserved → Pending）
  def activate
    if @kol.enqueue!
      redirect_to admin_kol_path(@kol), notice: "已转为待联系"
    else
      redirect_to admin_kol_path(@kol), alert: "该 KOL 缺少可触达的联系方式或必要变量，无法转入待联系"
    end
  end

  # 移出队列（Pending → Reserved）
  def deactivate
    @kol.dequeue!
    redirect_to admin_kol_path(@kol), notice: "已转为未开始"
  end

  def contact_now
    contact = KolContact.find_by(id: params[:kol_contact_id])
    account = Account.find_by(id: params[:account_id])
    result = KolScheduler.manual_contact(@kol, contact: contact, account: account, content: params[:content])
    if result[:ok]
      redirect_to admin_kol_path(@kol), notice: "已立即联系该 KOL"
    else
      redirect_to admin_kol_path(@kol), alert: result[:error]
    end
  end

  def add_message
    contact = KolContact.find_by(id: params[:kol_contact_id])
    account = Account.find_by(id: params[:account_id])
    content = params[:content].to_s.strip
    template_id = params[:template_id].to_s.strip

    # 内容为空时，若选择了模板则用模板渲染结果填充
    if content.blank? && template_id.present?
      template = MessageTemplate.find_by(id: template_id)
      content = template&.render_for(@kol).to_s.strip
    end

    if content.blank?
      redirect_to admin_kol_path(@kol), alert: "消息内容不能为空"
      return
    end

    # 若内容里仍残留未替换的 ${变量} 占位符，提醒补齐变量
    if content.include?("${")
      redirect_to admin_kol_path(@kol), alert: "消息内容中仍包含未填写的变量（${...}），请先补全后再发送"
      return
    end

    result = KolScheduler.manual_send(@kol, contact: contact, account: account, content: content)
    if result[:ok]
      redirect_to admin_kol_path(@kol), notice: "消息已发送"
    else
      redirect_to admin_kol_path(@kol), alert: result[:error]
    end
  end

  # 会话抽屉快捷回复：账号固定用「对方回复来的那个联系方式的账号」，防止串号
  def reply_message
    content = params[:content].to_s.strip
    template_id = params[:template_id].to_s.strip

    # 优先回复「已回复」的联系方式；其次用前端传入的；最后退回当前联系方式
    contact = @kol.kol_contacts.find_by(id: params[:kol_contact_id])
    contact ||= @kol.kol_contacts.where(status: KolContact.statuses[:replied]).order(id: :desc).first
    contact ||= @kol.current_contact

    # 优先用输入框内容；输入框为空时才用模板渲染
    if content.blank? && template_id.present?
      template = MessageTemplate.find_by(id: template_id)
      content = template&.render_for(@kol).to_s.strip
    end

    return render json: { success: false, message: "回复内容不能为空" } if content.blank?
    return render json: { success: false, message: "缺少联系渠道" } if contact.nil?

    # 回复对方优先用「上次联系账号」保持对话一致（历史账号）；没有则按 934 API 优先 + 同领域浏览器补充分配
    account = contact.last_outgoing_account || @kol.current_account || KolAccountAllocator.allocate_for_contact(contact)
    return render json: { success: false, message: "该 KOL 缺少可回复的内部账号" } if account.nil?

    result = KolScheduler.manual_send(@kol, contact: contact, account: account, content: content)
    if result[:ok]
      render json: { success: true, message: "回复已发送" }
    else
      render json: { success: false, message: result[:error] }
    end
  end

  # 会话抽屉快捷改状态 + 追加备注（status / note 至少一项）
  def quick_status
    status = params[:status].to_s
    note = params[:note].to_s.strip

    updates = {}
    if status.present?
      return render json: { success: false, message: "无效的状态" } unless Kol.statuses.key?(status)
      # 仅允许人工切换到 MANUAL_STATUS_KEYS 中的状态，其余为系统自动流转，防止人工破坏状态机
      return render json: { success: false, message: "该状态由系统自动流转，不可手动切换" } unless Kol::MANUAL_STATUS_KEYS.include?(status)
      updates[:status] = status
      updates[:next_action_at] = nil
    end
    if note.present?
      existing = @kol.notes.to_s.strip
      updates[:notes] = existing.present? ? "#{existing}\n#{note}" : note
    end

    return render json: { success: false, message: "没有可更新的内容" } if updates.empty?

    @kol.update!(updates)
    render json: { success: true, message: "已更新" }
  end

  # 达成：对方直接提供了联系方式 → 转入人工线下洽谈，停止自动化监测、不再尝试其他联系方式
  def mark_contact_obtained
    @kol.update!(status: :negotiating, next_action_at: nil)
    # 清理监测字段（replied 状态的联系方式本就不被轮询，这里清干净便于展示）
    @kol.kol_contacts.where(status: KolContact.statuses[:replied])
        .update_all(monitor_until: nil, next_poll_at: nil)
    respond_to do |format|
      format.html { redirect_to admin_kol_path(@kol), notice: "已标记达成（获得联系方式），转入人工洽谈" }
      format.json { render json: { success: true, message: "已标记达成，转入人工洽谈" } }
    end
  end

  def mark_outcome
    outcome = params[:outcome].to_s
    status = outcome == "cooperating" ? :cooperating : :failed
    @kol.update!(status: status, next_action_at: nil)
    redirect_to admin_kol_path(@kol), notice: "已更新合作结果"
  end

  def mark_auto_reply
    # 仅限「联系中/待回复」状态可标记自动回复，防止误操作破坏人工终态（洽谈中/已合作/已拒绝等）
    unless %w[contacting replied_unprocessed].include?(@kol.status.to_s)
      return respond_to do |format|
        format.html { redirect_to admin_kol_path(@kol), alert: "当前状态不可标记自动回复" }
        format.json { render json: { success: false, message: "当前状态不可标记自动回复" } }
      end
    end

    incoming = @kol.latest_incoming_reply
    ok = false
    if incoming
      incoming.update!(is_auto_reply: true)
      # 该回复是机器人自动回复：联系方式恢复「联系中」，继续监测当前渠道，
      # 2 个工作日后仍无真人回复则切换其他联系方式（与首次触达成功一致）
      contact = incoming.kol_contact
      if contact
        contact.update!(
          status: :contacting,
          monitor_until: KolScheduler.reply_monitor_days.days.from_now,
          last_sent_at: Time.current,
          next_poll_at: 12.hours.from_now,
          last_used_at: Time.current
        )
      end
      @kol.update!(status: :contacting, next_action_at: KolOutreachApi.next_wait_time)
      ok = true
    end

    respond_to do |format|
      format.html do
        if ok
          redirect_to admin_kol_path(@kol), notice: "已标记为自动回复，恢复等待倒计时"
        else
          redirect_to admin_kol_path(@kol), alert: "未找到可标记的回复"
        end
      end
      format.json do
        if ok
          render json: { success: true, message: "已标记为自动回复" }
        else
          render json: { success: false, message: "未找到可标记的回复" }
        end
      end
    end
  end

  private

  def set_kol
    @kol = Kol.find(params[:id])
  end

  # 回复账号是否可用：
  #   - X API 账号（934）：有有效 token 且未风控休眠即可（status 不影响 API 发送）
  #   - 浏览器账号：状态需为「正常」、绑定浏览器（非云手机）且未风控休眠
  def reply_account_usable?(account)
    return false if account.nil?
    return false if account.kol_sleeping?
    if KolAccountAllocator.x_api_account?(account)
      account.x_credential&.authorized?
    else
      account.status == "正常" && account.browser&.machine_host.present? && !account.browser&.cloud_phone?
    end
  end

  def load_dictionaries
    @domains = Domain.order(:name)
    @languages = Language.order(:id)
    @message_variables = MessageVariable.order(:id)
  end

  def kol_params
    params.require(:kol).permit(
      :name, :country, :owner, :notes, :status, :follower_tier,
      kol_contacts_attributes: [
        :id, :platform, :nickname, :url, :priority, :messaging_enabled, :dm_blocked_reason, :_destroy
      ]
    )
  end

  # 领域：combobox 提交名称，同名去重、不存在则创建
  def apply_domain(kol, attrs)
    return if attrs.nil?
    name = attrs[:domain_name].to_s.strip
    kol.domain_id = name.present? ? Domain.find_or_create_by_name(name)&.id : nil
  end

  # 语言：combobox 提交名称，同名去重、不存在则创建
  def apply_language(kol, attrs)
    return if attrs.nil?
    name = attrs[:language_name].to_s.strip
    kol.language_id = name.present? ? Language.find_or_create_by_name(name)&.id : nil
  end

  # 同步 KOL 变量值，并据实重算「待补全变量」标记。状态自动调整：
  #   - 待联系但缺变量 → 回落到「未开始」
  #   - 待联系但无可私信联系方式（对方关 DM / 平台未开发 / 私信关）→ 标记「无法联系」
  #   - 无法联系但已补可私信联系方式且变量完整 → 自动重新转「待联系」
  # 返回状态调整的提示语（未调整时返回 nil）。
  def finalize_kol(kol, variables_hash)
    kol.sync_variables!(variables_hash)

    # name 变量留空时自动取 KOL 名称，与批量导入 KolImporter.write_variables 的兜底逻辑一致。
    # 否则手动录入时「称呼(name)」留空会被 sync_variables! 判空删除，
    # 导致 missing_entry_variables 判定 name 缺失 → 显示「变量缺失」并回落到未开始。
    kol.set_variable!("name", kol.name) if kol.variable_value("name").blank?

    incomplete = kol.missing_entry_variables.any?
    has_contacts = kol.has_outreachable_contacts?

    notice = nil
    if kol.status.to_s == "pending"
      if incomplete
        kol.update!(status: :reserved)
        notice = "因缺少必要变量，已自动转为「未开始」"
      elsif !has_contacts
        kol.update!(status: :unreachable, next_action_at: nil)
        notice = "没有可私信的联系方式，已标记「无法联系」"
      end
    elsif kol.status.to_s == "unreachable" && has_contacts && !incomplete
      kol.update!(status: :pending, next_action_at: nil)
      notice = "已补充可私信联系方式，自动重新转为「待联系」"
    end

    kol.update!(variables_incomplete: incomplete)
    notice
  end

  def suggested_variables_for(kol)
    platforms = kol.kol_contacts.map(&:platform).compact
    MessageTemplate.suggested_variables(
      scenario: :first_contact,
      platforms: platforms,
      domain_id: kol.domain_id
    )
  end

  # 人工发送消息可选模板（渲染后的内容 + 缺失变量，供前端套用与提醒）
  def manual_templates_for(kol)
    MessageTemplate.order(:id).map do |t|
      {
        id: t.id,
        label: "#{t.scenario_label} · #{t.name}",
        content: t.render_for(kol).to_s,
        missing: kol.missing_variables(t.required_variable_keys)
      }
    end
  end

  # 为前端「按领域/平台动态匹配变量」准备数据
  def prepare_variable_data(kol)
    @template_var_data = MessageTemplate.where(scenario: :first_contact)
      .includes(:domain, :message_variables)
      .map do |t|
        {
          domain_name: t.domain&.name,
          platform: t.platform,
          variables: t.message_variables.map(&:identifier)
        }
      end
    @all_variables_data = @message_variables.map do |v|
      {
        identifier: v.identifier,
        name: v.name,
        description: v.description,
        value: kol.variable_value(v.identifier)
      }
    end
  end
end
