# 运营机器「离线」（进程整个停了、访问不通）的离线周期状态。
#
# 背景：机器离线时 /health 探测失败，PublishScheduler 会在发布前短路跳过该机器的任务，
#       但「发布短路」只在发布窗口触发、且不负责发现和告警。这里由独立的定时任务
#       （MachineOfflineMonitor 每 5 分钟）持续探测、记录离线时长、超时告警一次，
#       并在恢复后清空计时，避免每 5 分钟重复告警。
#
# 每台机器一条记录（machine_host 唯一）：
#   - offline_since  本轮离线起始时刻（首次探测到离线时写入；恢复后清空）
#   - notified_at    本轮是否已发过钉钉提醒（只提醒一次，避免每 5 分钟刷屏）
#   - last_message   最近一次处理结果摘要（告警/恢复情况）
class CreateMachineOfflineStates < ActiveRecord::Migration[6.1]
  def change
    create_table :machine_offline_states do |t|
      t.string   :machine_host, null: false, comment: "运营机器域名（唯一）"
      t.datetime :offline_since, comment: "本轮离线起始时刻（恢复后置空）"
      t.datetime :notified_at, comment: "本轮已发钉钉提醒的时刻（只提醒一次）"
      t.text     :last_message, comment: "最近一次处理结果摘要（告警/恢复情况）"

      t.timestamps
    end

    add_index :machine_offline_states, :machine_host, unique: true
  end
end
