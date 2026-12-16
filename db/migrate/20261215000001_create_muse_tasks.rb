class CreateMuseTasks < ActiveRecord::Migration[6.1]
  def change
    create_table :muse_tasks, comment: 'muse 视频资源队列' do |t|
      t.string   :task_uuid, comment: '任务唯一标识'
      t.string   :theme, comment: '内容主题'
      t.text     :title, comment: '发布标题'
      t.text     :description, comment: '视频描述'
      t.text     :media_url, comment: '视频 URL'
      t.integer  :platform, comment: '目标发布平台'
      t.integer  :status, default: 0, comment: '任务状态 pending/waiting_publish/executing/success/failed/claimed'
      t.bigint   :account_id, comment: '发布账号ID'
      t.bigint   :browser_id, comment: '执行任务的浏览器ID'
      t.integer  :failure_count, default: 0, null: false, comment: '发布失败次数'
      t.datetime :start_at, comment: '任务开始时间'
      t.datetime :actual_publish_time, comment: '实际发布时间'
      t.text     :error_msg, comment: '错误信息/失败原因'

      t.timestamps
    end

    add_index :muse_tasks, :task_uuid, unique: true
    add_index :muse_tasks, :platform
    add_index :muse_tasks, :status
    add_index :muse_tasks, :theme
    add_index :muse_tasks, :account_id
    add_index :muse_tasks, :browser_id
  end
end
