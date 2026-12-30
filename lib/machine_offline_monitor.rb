# 运营机器「离线」（进程整个停了、访问不通）的自动监测与钉钉告警
#
# 背景：机器离线时 PublishScheduler 会在发布前短路跳过该机器的任务（见
#       MachineTaskMonitor.online_hosts / online_host?），但「发布短路」只在发布窗口触发，
#       且不负责发现和告警。本监控独立每 5 分钟跑一次，持续探测所有机器、记录离线时长、
#       超阈值发一次钉钉告警，恢复后清空计时。
#
# 闭环（每 5 分钟一轮，见 config/schedule.rb）：
#   1. 探测所有 Machine.host 的 /health（无需鉴权，5s 超时）
#   2. 在线：若之前处于离线周期则结束周期（清 offline_since / notified_at）
#   3. 离线：记录 offline_since；超过 THRESHOLD（默认 10 分钟）且本轮未提醒过 → 发一次钉钉
#
# 与 MachinePauseMonitor 的分工：
#   - MachinePauseMonitor 处理「机器活着但 Undetectable 停 → 任务 paused」（靠 resume 自动恢复）
#   - 本监控处理「机器进程整个挂了、HTTP 不通」（靠发布短路 + 人工告警）
module MachineOfflineMonitor
  # 离线多久仍未恢复就发钉钉告警
  THRESHOLD = 10.minutes
  # 钉钉机器人（config/dingtalk.yml）
  ROBOT = :agic_zyt

  class << self
    # 入口：扫一遍所有机器（由定时任务每 5 分钟调用）
    def run
      hosts = MachineTaskMonitor.machine_ips
      if hosts.empty?
        Rails.logger.info "[MachineOfflineMonitor] 没有配置运营机器，跳过"
        return
      end

      online_map = MachineTaskMonitor.online_hosts(hosts)

      hosts.each do |host|
        begin
          process(host, online_map[host])
        rescue => e
          Rails.logger.error "[MachineOfflineMonitor] 处理 #{host} 异常: #{e.class} #{e.message}"
        end
      end

      Rails.logger.info "[MachineOfflineMonitor] 本轮检查完成"
    end

    # 处理单台机器：在线结束周期；离线累计时长并视情况告警
    def process(host, online)
      state = MachineOfflineState.find_or_initialize_by(machine_host: host)

      if online
        if state.persisted? && state.offline_since.present?
          Rails.logger.info "[MachineOfflineMonitor] #{host} 已恢复在线，结束离线周期并触发补发/对账"
          state.finish_cycle!(message: '已恢复在线')
          recover_host(host)
        end
        return
      end

      # 离线：首次离线记录起始时刻
      if state.offline_since.nil?
        state.offline_since = Time.current
        state.save!
      end

      elapsed = state.offline_seconds
      return if elapsed < THRESHOLD.to_i
      return if state.notified?

      # 发送成功才记 notified_at —— 本轮只提醒一次；发送失败下一轮再试
      if notify(host, state)
        state.update!(notified_at: Time.current,
                      last_message: "已发离线告警（离线 #{elapsed / 60} 分钟）")
      end
    end

    # 机器恢复在线后：立即对账（补处理/重置中断丢失任务）+ 补发积压的待发布任务，
    # 不用等下一个固定发布窗口或下一轮对账。
    def recover_host(host)
      AsyncTaskReconciler.run
      PublishScheduler.run
    rescue => e
      Rails.logger.error "[MachineOfflineMonitor] #{host} 恢复后补发/对账异常: #{e.class} #{e.message}"
    end

    # 发钉钉告警（本轮只发一次，由 MachineOfflineState#notified_at 保证）
    def notify(host, state)
      minutes = state.offline_seconds / 60
      content = [
        "【机器离线告警】机器 #{host}",
        "已离线约 #{minutes} 分钟，其浏览器发布任务本轮已全部跳过。",
        "请检查该机器的程序是否已停止（进程退出/网络不通）。",
        "机器恢复后系统会自动继续发布，无需手动处理任务。"
      ].join("\n")

      if Dingtalk.send_text(ROBOT, content)
        Rails.logger.info "[MachineOfflineMonitor] #{host} 已发钉钉告警（#{ROBOT}）"
        true
      else
        Rails.logger.error "[MachineOfflineMonitor] #{host} 钉钉告警发送失败（检查 config/dingtalk.yml 的 #{ROBOT}），下一轮重试"
        false
      end
    end
  end
end
