# 统一异步任务对账器：对「下发到机器端、超时仍未回调」的登记记录（BrowserTaskRecord）做兜底。
#
# 背景：各种「服务端互动」功能（发布/养号/采集/私信/查回复/评论等）都是 async 下发到机器端、
#       完成后回调 /browser_tasks/result。若机器端中途断开或回调丢失，任务会卡在 pending/executing。
#       本对账器统一兜底这些场景，替代过去各模块各自为政的超时处理。
#
# 稳定性四条（对应「不误重置 / 不重复发 / 不丢回调 / 可观测」）：
#   1. 机器离线整机跳过：探测 /health，离线机器不重置、不补处理（避免网络抖动被误判丢失→重复下发）；
#   2. 只对「明确终态」补处理、「明确中断/丢失」才重置，running/queued/paused 一律继续等；
#   3. 状态抢占：补处理/重置都用 where(status: pending).update_all，与回调并发时只有一方生效；
#   4. 每次动作落日志 + 更新 BrowserTaskRecord 状态，后台「异步任务」页可查。
#
# 闭环：每 5 分钟由 config/schedule.rb 调用；机器从离线恢复在线时由 MachineOfflineMonitor 立即触发一次。
module AsyncTaskReconciler
  class << self
    def run
      hosts = MachineTaskMonitor.machine_ips
      if hosts.empty?
        Rails.logger.info "[AsyncTaskReconciler] 没有配置运营机器，跳过"
        return 0
      end

      # 1. 机器健康探测（并行），离线机器整机跳过
      online_map = MachineTaskMonitor.online_hosts(hosts)
      online_hosts = online_map.select { |_, ok| ok }.keys

      # 2. 取「超时且仍 pending」的登记记录
      overdue = BrowserTaskRecord.pending.select { |r| overdue?(r) }
      return 0 if overdue.empty?

      reconciled = 0
      overdue.group_by(&:machine_ip).each do |machine_ip, records|
        unless online_hosts.include?(machine_ip)
          Rails.logger.info "[AsyncTaskReconciler] 机器 #{machine_ip} 离线，跳过其 #{records.size} 条 pending 记录"
          next
        end

        records.each do |record|
          reconciled += 1 if reconcile_record(record)
        end
      end

      Rails.logger.info "[AsyncTaskReconciler] 本轮对账处理 #{reconciled} 条"
      reconciled
    end

    # 是否已超时：created_at 超过该任务类型阈值
    def overdue?(record)
      threshold = record.timeout_seconds.presence || AsyncTaskTimeout.for(record.task_type)
      record.created_at <= Time.current - threshold.to_i
    end

    # 对账单条记录：查机器端真实状态，分类处理
    def reconcile_record(record)
      remote = TaskScheduler.fetch_remote_task(record.machine_ip, record.machine_task_id)
      status = remote ? remote['status'].to_s : nil

      if status && TaskScheduler::MACHINE_TERMINAL_STATUSES.include?(status)
        reconcile_terminal(record, status, remote)
      elsif status && (TaskScheduler::MACHINE_RUNNING_STATUSES.include?(status) || status == TaskScheduler::MACHINE_PAUSED_STATUS)
        # 仍在排队/执行/暂停：刷新 last_seen_at，继续等，绝不重置
        BrowserTaskRecord.where(id: record.id, status: BrowserTaskRecord::STATUS_PENDING)
                         .update_all(last_seen_at: Time.current, updated_at: Time.current)
        false
      else
        reconcile_lost(record, status)
      end
    rescue => e
      Rails.logger.error "[AsyncTaskReconciler] 对账 #{record.machine_task_id} 异常: #{e.class} #{e.message}"
      false
    end

    # 机器端已有终态：补处理（等价补一次回调），状态抢占保证与回调并发时只处理一次
    def reconcile_terminal(record, status, remote)
      updated = BrowserTaskRecord.where(id: record.id, status: BrowserTaskRecord::STATUS_PENDING)
                                 .update_all(
                                   status: (status == 'success' ? BrowserTaskRecord::STATUS_SUCCESS : BrowserTaskRecord::STATUS_FAILED),
                                   message: remote['message'], last_seen_at: Time.current, updated_at: Time.current
                                 )
      return false if updated.zero?

      Rails.logger.info "[AsyncTaskReconciler] #{record.machine_task_id} 机器端终态=#{status}，补处理 #{record.ref}"
      BrowserTaskResultHandler.process(ref: record.ref, status: status, message: remote['message'], result: remote['result'])
      true
    end

    # 机器端中断/查不到：重置业务任务，状态抢占保证幂等
    def reconcile_lost(record, status)
      updated = BrowserTaskRecord.where(id: record.id, status: BrowserTaskRecord::STATUS_PENDING)
                                 .update_all(
                                   status: BrowserTaskRecord::STATUS_UNKNOWN,
                                   message: '机器端任务丢失（对账重置）', updated_at: Time.current
                                 )
      return false if updated.zero?

      interrupted = status == TaskScheduler::MACHINE_INTERRUPTED_STATUS
      Rails.logger.warn "[AsyncTaskReconciler] #{record.machine_task_id} #{interrupted ? 'interrupted' : '查不到'}，重置 #{record.ref}"
      TaskScheduler.reset_task_by_ref(record.ref)
      true
    end
  end
end
