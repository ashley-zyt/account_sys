# == Schema Information
#
# Table name: muse_tasks
#
#  id                                                                        :bigint           not null, primary key
#  actual_publish_time(实际发布时间)                                         :datetime
#  description(视频描述)                                                     :text(65535)
#  error_msg(错误信息/失败原因)                                              :text(65535)
#  failure_count(发布失败次数)                                               :integer          default(0), not null
#  media_url(视频 URL)                                                       :text(65535)
#  platform(目标发布平台)                                                    :integer
#  start_at(任务开始时间)                                                    :datetime
#  status(任务状态 pending/waiting_publish/executing/success/failed/claimed) :integer          default("pending")
#  task_uuid(任务唯一标识)                                                   :string(255)
#  theme(内容主题)                                                           :string(255)
#  title(发布标题)                                                           :text(65535)
#  created_at                                                                :datetime         not null
#  updated_at                                                                :datetime         not null
#  account_id(发布账号ID)                                                    :bigint
#  browser_id(执行任务的浏览器ID)                                            :bigint
#
# Indexes
#
#  index_muse_tasks_on_account_id  (account_id)
#  index_muse_tasks_on_browser_id  (browser_id)
#  index_muse_tasks_on_platform    (platform)
#  index_muse_tasks_on_status      (status)
#  index_muse_tasks_on_task_uuid   (task_uuid) UNIQUE
#  index_muse_tasks_on_theme       (theme)
#
class MuseTask < ApplicationRecord
  belongs_to :browser, optional: true
  belongs_to :account, optional: true

  enum status: {
    pending: 0,          # 待分配账号
    waiting_publish: 1,  # 等待发布
    executing: 2,        # 执行中
    success: 3,          # 成功
    failed: 4,           # 失败
    claimed: 5           # 人工认领（终态，系统不再发布）
  }

  enum platform: {
    facebook: 1,
    twitter: 2,
    tiktok: 3,
    youtube: 4,
    instagram: 5
  }

  validates :task_uuid, presence: true, uniqueness: true
  validates :media_url, presence: true
  validates :theme, presence: true
  validates :platform, presence: true
  # 非 pending 状态必须有账号
  validates :account_id, presence: true, unless: :pending?

  before_validation :generate_task_uuid, on: :create

  scope :runnable, -> { where(status: :waiting_publish) }

  def self.ransackable_attributes(auth_object = nil)
    %w[id task_uuid theme title description media_url platform status account_id browser_id failure_count error_msg start_at actual_publish_time created_at updated_at]
  end

  def self.ransackable_associations(auth_object = nil)
    %w[account browser]
  end

  private

  def generate_task_uuid
    self.task_uuid ||= "MUSE-#{SecureRandom.uuid}"
  end
end
