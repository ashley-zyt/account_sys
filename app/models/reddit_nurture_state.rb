# == Schema Information
#
# Table name: reddit_nurture_states
#
#  id                                                                                                  :bigint           not null, primary key
#  last_info(最近一次机器端返回的 info)                                                                :text(65535)
#  last_nurture_at(上次养号时间（决定轮转顺序）)                                                       :datetime
#  nurture_count(累计养号次数（= 浏览次数）)                                                           :integer          default(0), not null
#  nurturing(是否有进行中的异步检测（防重复下发）)                                                     :boolean          default(FALSE), not null
#  profile_name(浏览器 profile_name 冗余（便于查询/展示）)                                             :string(255)
#  status(最近一次养号状态分类（normal/human_verify/network_banned/not_logged_in/unknown/nav_failed）) :string(255)
#  created_at                                                                                          :datetime         not null
#  updated_at                                                                                          :datetime         not null
#  browser_id(关联浏览器（1:1，一个浏览器对应一个 Reddit 账号）)                                       :bigint           not null
#
# Indexes
#
#  index_reddit_nurture_states_on_browser_id       (browser_id) UNIQUE
#  index_reddit_nurture_states_on_last_nurture_at  (last_nurture_at)
#
class RedditNurtureState < ApplicationRecord
  belongs_to :browser
  has_many :reddit_nurture_logs, dependent: :destroy

  validates :browser_id, presence: true, uniqueness: true

  # 结果分类（与机器端 info 对应）
  STATUS_STYLES = {
    'normal'          => { label: '正常登录', bg: 'rgba(34, 197, 94, 0.1)', color: '#22c55e' },
    'human_verify'    => { label: '人机验证', bg: 'rgba(245, 158, 11, 0.1)', color: '#f59e0b' },
    'network_banned'  => { label: '账号封禁', bg: 'rgba(239, 68, 68, 0.1)', color: '#ef4444' },
    'not_logged_in'   => { label: '未登录', bg: 'rgba(239, 68, 68, 0.1)', color: '#ef4444' },
    'unknown'         => { label: '待人工验证', bg: 'rgba(156, 163, 175, 0.1)', color: '#9ca3af' },
    'nav_failed'      => { label: '网络问题', bg: 'rgba(245, 158, 11, 0.1)', color: '#f59e0b' }
  }.freeze

  RESULT_LABELS = STATUS_STYLES.transform_values { |v| v[:label] }.freeze

  def status_label
    RESULT_LABELS[status.to_s] || status.to_s
  end

  def status_style
    STATUS_STYLES[status.to_s] || STATUS_STYLES['unknown']
  end

  def self.ransackable_attributes(auth_object = nil)
    %w[id browser_id profile_name status last_nurture_at nurture_count created_at updated_at]
  end

  def self.ransackable_associations(auth_object = nil)
    %w[browser]
  end

  # 统计概览（Reddit 列表页顶部展示）
  def self.statistics
    total = count
    status_counts = group(:status).count

    total_nurture = sum(:nurture_count).to_i
    avg_nurture = total.zero? ? 0.0 : (total_nurture.to_f / total).round(1)

    today_nurture = RedditNurtureLog.where(executed_at: Time.current.all_day).count

    to_abnormal, to_normal = compute_transitions

    {
      total: total,
      status_counts: status_counts,
      total_nurture: total_nurture,
      avg_nurture: avg_nurture,
      today_nurture: today_nurture,
      to_abnormal: to_abnormal,
      to_normal: to_normal
    }
  end

  # 状态流转（最近一轮）：对比每个账号最近两次养号的 result。
  # @return [Array<Integer>] [正常→异常 数量, 异常→正常（恢复）数量]
  def self.compute_transitions
    rows = RedditNurtureLog.order(executed_at: :desc, id: :desc)
                           .pluck(:reddit_nurture_state_id, :result)

    # rows 已按时间倒序，取每个账号前两条
    last_two = {}
    rows.each do |state_id, result|
      arr = (last_two[state_id] ||= [])
      arr << result if arr.size < 2
    end

    to_abnormal = 0
    to_normal = 0
    last_two.each_value do |results|
      next if results.size < 2
      prev = results[1]   # 上一次
      latest = results[0] # 最近一次
      if prev == 'normal' && latest != 'normal'
        to_abnormal += 1
      elsif prev != 'normal' && latest == 'normal'
        to_normal += 1
      end
    end

    [to_abnormal, to_normal]
  end
end
