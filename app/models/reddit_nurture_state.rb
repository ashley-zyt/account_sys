# == Schema Information
#
# Table name: reddit_nurture_states
#
#  id                                                                                                  :bigint           not null, primary key
#  enabled(是否参与养号轮询)                                                                           :boolean          default(TRUE), not null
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
#  index_reddit_nurture_states_on_enabled          (enabled)
#  index_reddit_nurture_states_on_last_nurture_at  (last_nurture_at)
#
class RedditNurtureState < ApplicationRecord
  belongs_to :browser
  has_many :reddit_nurture_logs, dependent: :destroy

  validates :browser_id, presence: true, uniqueness: true

  # 结果分类（与机器端 info 对应）
  RESULT_LABELS = {
    'normal'          => '正常登录',
    'human_verify'    => '人机验证',
    'network_banned'  => '网络封禁',
    'not_logged_in'   => '未登录',
    'unknown'         => '待人工验证',
    'nav_failed'      => '导航失败'
  }.freeze

  def status_label
    RESULT_LABELS[status.to_s] || status.to_s
  end

  def self.ransackable_attributes(auth_object = nil)
    %w[id browser_id profile_name enabled status last_nurture_at nurture_count created_at updated_at]
  end

  def self.ransackable_associations(auth_object = nil)
    %w[browser]
  end
end
