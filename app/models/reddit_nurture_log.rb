# == Schema Information
#
# Table name: reddit_nurture_logs
#
#  id                       :bigint           not null, primary key
#  reddit_nurture_state_id  :bigint           not null
#  browser_id               :bigint
#  result                   :string(255)
#  info                     :text(65535)
#  machine                  :string(255)
#  executed_at              :datetime
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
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
