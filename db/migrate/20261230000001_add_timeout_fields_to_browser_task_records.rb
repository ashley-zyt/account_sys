class AddTimeoutFieldsToBrowserTaskRecords < ActiveRecord::Migration[6.1]
  def change
    add_column :browser_task_records, :timeout_seconds, :integer
    add_column :browser_task_records, :last_seen_at, :datetime
  end
end
