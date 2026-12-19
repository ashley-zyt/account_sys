# == Schema Information
#
# Table name: machine_offline_states
#
#  id                                                  :bigint           not null, primary key
#  last_message(最近一次处理结果摘要（告警/恢复情况）) :text(65535)
#  machine_host(运营机器域名（唯一）)                  :string(255)      not null
#  notified_at(本轮已发钉钉提醒的时刻（只提醒一次）)   :datetime
#  offline_since(本轮离线起始时刻（恢复后置空）)       :datetime
#  created_at                                          :datetime         not null
#  updated_at                                          :datetime         not null
#
# Indexes
#
#  index_machine_offline_states_on_machine_host  (machine_host) UNIQUE
#
class MachineOfflineState < ApplicationRecord
  validates :machine_host, presence: true, uniqueness: true

  scope :offline, -> { where.not(offline_since: nil) }

  # 标记本轮已提醒（只提醒一次，避免每 5 分钟刷屏）
  def notified?
    notified_at.present?
  end

  def offline_seconds
    offline_since ? (Time.current - offline_since).to_i : 0
  end

  # 结束本轮离线周期：清计时与提醒标记（恢复在线后调用）
  def finish_cycle!(message: nil)
    attrs = { offline_since: nil, notified_at: nil }
    attrs[:last_message] = message if message.present?
    update!(attrs)
  end
end
