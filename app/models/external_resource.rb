# == Schema Information
#
# Table name: external_resources
#
#  id          :bigint           not null, primary key
#  description :text(65535)
#  media_type  :integer          default("image"), not null
#  media_urls  :text(65535)
#  platforms   :text(65535)
#  source      :string(255)      default("grok_bot"), not null
#  status      :integer          default("pending"), not null
#  text        :text(65535)
#  theme       :string(255)      not null
#  title       :string(255)
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#
# Indexes
#
#  index_external_resources_on_source  (source)
#  index_external_resources_on_status  (status)
#  index_external_resources_on_theme   (theme)
#
class ExternalResource < ApplicationRecord
  serialize :media_urls, JSON
  serialize :platforms, JSON

  has_many :external_publish_tasks, dependent: :destroy

  # 来源：自由字符串（如 "grok_bot" / "manual" 等），由接口 source 入参传入，默认 "grok_bot"

  # 媒体形态：主媒体类型（text 字段独立，可与任意媒体形态组合）
  enum media_type: {
    video: 0,
    image: 1,
    text: 2
  }

  enum status: {
    pending: 0,       # 待生成发布任务
    queued: 1,        # 已生成发布任务
    published: 2,     # 已发布
    failed: 3         # 失败
  }

  validates :theme, presence: true

  def media_urls
    super || []
  end

  def platforms
    super || []
  end

  # 根据关联发布任务回写资源状态：
  #   - 仍有未终态任务（pending / waiting_publish / executing）→ 不处理
  #   - 全部终态后：任一成功 → published；否则 → failed
  def sync_status_from_tasks!
    tasks = external_publish_tasks.reload
    return if tasks.empty?
    return if tasks.any? { |t| t.pending? || t.waiting_publish? || t.executing? }

    tasks.any?(&:success?) ? published! : failed!
  end
end
