# KOL 触达模块

## 一、通道模型（唯一决策点）

触达通道由**平台本身**决定，代码唯一入口是 `KolContact#x_api_channel?`：

| 平台 | 通道 | 说明 |
|---|---|---|
| twitter | X API | 发私信 `KolXOutreach`，查回复 `KolXOutreach.fetch_replies`，固定账号 934 |
| instagram | 浏览器 | `KolOutreachApi`（当前已停用，`messaging_enabled=false`）|
| 其它 | 不支持 | 不参与自动触达 |

- **不再有 `outreach_channel` 字段**（已删除），不要按单条联系方式标记通道。
- twitter 固定账号 `KolAccountAllocator::TWITTER_PINNED_ACCOUNT_ID = 934`，失败不回退其它账号（934 失败仍休眠，人工在「限制管理」解除）。

## 二、账号分配

- twitter → 固定 934；其它平台 → 按近 7 条发文平均浏览量排序
- 每日上限 `max_contacts_per_day`（默认 5，可 `config/kol_scheduler.yml` 覆盖）
- 5 分钟频控 + 全局 5 分钟节流
- 失败 `account_risk` → 休眠账号 100 年（人工解除）

## 三、KOL 状态机（10 态）

| 状态 | 含义 | 流转去向 |
|---|---|---|
| reserved | 未开始 | 人工 enqueue → pending |
| pending | 待联系 | 触达成功 → contacting；无渠道 → unreachable |
| contacting | 联系中 | 有回复 → replied_unprocessed；超时 → unresponsive |
| replied_unprocessed | 待回复 | 人工处理 |
| negotiating | 人工洽谈中 | 人工终态 |
| cooperating | 已合作 | 人工终态 |
| failed | 已拒绝 | 人工终态 |
| unresponsive | 未回复 | 终态，**有新渠道时人工跑 revive_kols.rb 复活** |
| unreachable | 无法联系 | 有新渠道时人工跑 revive_kols.rb 复活 |
| in_conversation | 跟进中 | 人工回复后监测当前渠道 |

联系方式状态：`active / disabled / contacting / replied / unresponsive`（5 态）。

## 四、核心流程

- `KolScheduler.run`（每小时）：`process_pending`（首次触达）→ `process_due_contacting`（到期切换渠道）→ `process_contact_expiry`（监测到期重算状态）
- `KolReplyPoller.run`（查回复，按 next_poll_at 衰减）
- `process_send_timeouts`（发送超时兜底，会回退卡死的 KOL）

## 五、状态守卫（防止人工破坏状态机）

- `quick_status` 只允许切到 `MANUAL_STATUS_KEYS` 中的状态
- `mark_auto_reply` 仅限 contacting / replied_unprocessed
- `mark_contact_obtained` / `mark_outcome` 为人工终态入口

## 六、常用运维脚本（scripts/ 下保留）

| 脚本 | 用途 |
|---|---|
| `diagnose_kol_governance.rb` | 数据治理诊断（只读）|
| `normalize_kol_governance.rb` | 一次性归一：联系方式归一 + KOL 状态归位 |
| `revive_kols.rb` | 复活未回复/无法联系（有新渠道才复活，人工触发）|
| `diagnose_kol_pending.rb` | 诊断待联系队列为何不发 |

历史一次性脚本已归档到 `scripts/archive/`。
