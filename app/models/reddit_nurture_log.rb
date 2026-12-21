# == Schema Information
#
# Table name: reddit_nurture_logs
#
#  id                                                                                      :bigint           not null, primary key
#  executed_at(养号执行时间)                                                               :datetime
#  info(机器端原始返回信息)                                                                :text(65535)
#  machine(机器域名快照)                                                                   :string(255)
#  result(结果分类（normal/human_verify/network_banned/not_logged_in/unknown/nav_failed）) :string(255)
#  created_at                                                                              :datetime         not null
#  updated_at                                                                              :datetime         not null
#  browser_id(浏览器快照)                                                                  :bigint
#  reddit_nurture_state_id(关联养号状态)                                                   :bigint           not null
#
# Indexes
#
#  index_reddit_nurture_logs_on_browser_id               (browser_id)
#  index_reddit_nurture_logs_on_executed_at              (executed_at)
#  index_reddit_nurture_logs_on_reddit_nurture_state_id  (reddit_nurture_state_id)
#
class RedditNurtureLog < ApplicationRecord
  belongs_to :reddit_nurture_state
  belongs_to :browser, optional: true

  def result_label
    RedditNurtureState::RESULT_LABELS[result.to_s] || result.to_s
  end
end
