# 废弃 reddit_nurture_states 的 enabled 字段：
# 养号启用改为「状态正常（status=normal）」自动判断，不再用 enabled 开关。
class RemoveEnabledFromRedditNurtureStates < ActiveRecord::Migration[6.1]
  def change
    remove_column :reddit_nurture_states, :enabled, :boolean
  end
end
