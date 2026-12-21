# Reddit 养号模块数据表
#
# reddit_nurture_states：每个浏览器（= 一个 Reddit 账号）一条养号状态，1:1 由调度器轮询时自动建立。
# reddit_nurture_logs：每次养号操作一条明细，用于回溯状态与统计养号次数。
class CreateRedditNurtureTables < ActiveRecord::Migration[6.1]
  def change
    create_table :reddit_nurture_states do |t|
      t.bigint   :browser_id, null: false, comment: "关联浏览器（1:1，一个浏览器对应一个 Reddit 账号）"
      t.string   :profile_name, comment: "浏览器 profile_name 冗余（便于查询/展示）"
      t.boolean  :enabled, default: true, null: false, comment: "是否参与养号轮询"
      t.string   :status, comment: "最近一次养号状态分类（normal/human_verify/network_banned/not_logged_in/unknown/nav_failed）"
      t.text     :last_info, comment: "最近一次机器端返回的 info"
      t.datetime :last_nurture_at, comment: "上次养号时间（决定轮转顺序）"
      t.integer  :nurture_count, default: 0, null: false, comment: "累计养号次数（= 浏览次数）"
      t.boolean  :nurturing, default: false, null: false, comment: "是否有进行中的异步检测（防重复下发）"

      t.timestamps
    end

    add_index :reddit_nurture_states, :browser_id, unique: true
    add_index :reddit_nurture_states, :enabled
    add_index :reddit_nurture_states, :last_nurture_at

    create_table :reddit_nurture_logs do |t|
      t.bigint   :reddit_nurture_state_id, null: false, comment: "关联养号状态"
      t.bigint   :browser_id, comment: "浏览器快照"
      t.string   :result, comment: "结果分类（normal/human_verify/network_banned/not_logged_in/unknown/nav_failed）"
      t.text     :info, comment: "机器端原始返回信息"
      t.string   :machine, comment: "机器域名快照"
      t.datetime :executed_at, comment: "养号执行时间"

      t.timestamps
    end

    add_index :reddit_nurture_logs, :reddit_nurture_state_id
    add_index :reddit_nurture_logs, :browser_id
    add_index :reddit_nurture_logs, :executed_at
  end
end
