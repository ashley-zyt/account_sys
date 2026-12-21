# == Schema Information
#
# Table name: reddit_nurture_states
#
#  id                 :bigint           not null, primary key
#  browser_id         :bigint           not null
#  profile_name       :string(255)
#  enabled            :boolean          default(TRUE), not null
#  status             :string(255)
#  last_info          :text(65535)
#  last_nurture_at    :datetime
#  nurture_count      :integer          default(0), not null
#  nurturing          :boolean          default(FALSE), not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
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
