# 外部资源 API 说明
域名：agweb.juzhiic.com，email:api_user@text.com, password:apizaq12wsx
一个接口、两种模式：

| 模式 | 触发条件 | 行为 |
|---|---|---|
| 存储（待调度） | 不传 `account_id` | 落库资源 + 任务置 `pending`，等调度器分配账号后发布 |
| 存储 + 立即发布 | 传 `account_id` | 落库资源 + 任务绑定账号并立即触发发布，记录可追溯 |

---

## 1. 鉴权接口

所有业务接口都需要先登录换取 Bearer Token。

### POST /api/v1/auth/login

**请求体（application/json）**

```json
{ "email": "管理员邮箱", "password": "密码" }
```

**成功返回（200）**

```json
{
  "code": 200,
  "msg": "登录成功",
  "data": { "token": "xxxx", "expires_in": 86400 }
}
```

- `token` 有效期 24 小时（`expires_in` 单位为秒）。
- 后续请求在请求头加：`Authorization: Bearer <token>`

**失败返回（401）**

```json
{ "code": 401, "msg": "邮箱或密码错误" }
```

---

## 2. 外部资源接口

### POST /api/v1/external_resources

**请求头**

```
Authorization: Bearer <token>
Content-Type: application/json        # 仅传 media_urls 时
Content-Type: multipart/form-data     # 传 media_files[] 本地文件时
```

**入参**

| 字段 | 类型 | 必填 | 说明 |
|---|---|---|---|
| `theme` | string | 是 | 主题名，**必须已存在于 Theme 表**，不存在直接报错、不自动创建 |
| `source` | string | 否 | 来源标识，自由字符串，默认 `grok_bot`（可自定义，如 `manual` 等） |
| `media_type` | string | 是 | 媒体形态：`video` / `image` / `text` |
| `text` | string | 条件 | 文字内容/通用正文；`text` 形态必填，其余可空 |
| `title` | string | 否 | 视频标题（youtube 等需要独立标题的平台）；不传则回退为 `text` 前 100 字符 |
| `description` | string | 否 | 视频描述（youtube 等平台）；不传则为空 |
| `media_urls` | array | 条件 | 媒体 URL 数组（`image` 1~4 张 / `video` 仅 1 个 / `text` 为空）；可填公网 URL，或填 OSS 直传后拿到的 key（如 `external/xxx.mp4`） |
| `media_files[]` | file | 否 | 本地媒体文件（multipart 上传），服务端先传到 OSS，`media_urls` 存 OSS key（发布时动态生成签名链接）；与 `media_urls` 可混用 |
| `platforms` | array | 否 | 目标平台，默认 `["twitter"]`；**传 `account_id` 时忽略，改用账号平台** |
| `account_id` | integer | 否 | 账号 ID；传了走「存储 + 立即发布」，不传走「存储待调度」 |

**平台枚举（`platforms` / `account.platform` 统一）**

| 值 | 含义 |
|---|---|
| `facebook` | Facebook |
| `twitter` | Twitter / X |
| `tiktok` | TikTok |
| `youtube` | YouTube |
| `instagram` | Instagram |

**媒体形态枚举（`media_type`）**

| 值 | 含义 |
|---|---|
| `video` | 视频 |
| `image` | 图片 |
| `text` | 纯文字 |

> 入参传的是**字符串 key**（如 `"image"`、`"twitter"`），不是整数枚举值。

---

## 3. 校验规则（按代码执行顺序）

1. `theme` 为空 → `theme 必填`
2. `media_type` 为空 → `media_type 必填`
3. `media_type` 非法 → `media_type 非法：xxx（仅支持 video/image/text）`
4. `theme` 在 Theme 表不存在 → `主题不存在：xxx`
   （说明：`media_files[]` 会**先上传转 OSS 并合并进 `media_urls`**，再做下面的数量校验）
5. 资源数量校验：
   - `image` 且 `media_urls` 为空 → `image 形态需要至少 1 张图片（media_urls）`
   - `image` 且 `media_urls` 数量 > 4 → `image 形态最多 4 张图片`
   - `video` 且 `media_urls` 数量 ≠ 1 → `video 形态需要且仅需 1 个视频（media_urls）`
   - `text` 且 `text` 为空 → `text 形态需要 text 内容`
6. `platforms` 中任一个非法 → `平台非法：xxx`
7. `account_id` 传了但账号不存在 → `账号不存在：xxx`

---

## 4. 两种模式

### 模式 A：存储（待调度，默认，不传 `account_id`）

- 落库 `ExternalResource`（status=queued）+ 每个平台一条 `ExternalPublishTask`（status=pending）
- 等调度器分配账号后发布；**需要系统里存在 `work_type="外部资源"` 且主题/平台匹配的账号**，否则任务会一直 pending

### 模式 B：存储 + 立即发布（传 `account_id`）

- 落库同上，但任务直接绑定该账号、`status=waiting_publish`
- 接口返回后**异步**触发发布（不等发布完成）

---

## 5. 返回结构

**成功（200）**

```json
{
  "code": 200,
  "msg": "success",
  "data": {
    "resource_id": 1,
    "created_count": 1,
    "task_ids": [1],
    "immediate": true
  }
}
```

- `immediate`: `true` 表示「存储 + 立即发布」，`false` 表示「存储待调度」

**失败（400）**

```json
{ "code": 400, "msg": "主题不存在：xxx" }
```

**服务器异常（500）**

```json
{ "code": 500, "msg": "服务器错误：xxx" }
```

---

## 6. 完整示例

**纯文字（存储待调度）**

```bash
curl -X POST https://域名/api/v1/external_resources \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"theme":"某主题","media_type":"text","text":"纯文字内容","platforms":["twitter"]}'
```

**图文（多图，存储 + 立即发布到指定账号）**

```bash
curl -X POST https://域名/api/v1/external_resources \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"theme":"某主题","media_type":"image","text":"图文说明","media_urls":["https://img1.png","https://img2.png"],"account_id":123}'
```

**视频（仅 1 个，存储 + 立即发布）**

```bash
curl -X POST https://域名/api/v1/external_resources \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"theme":"某主题","media_type":"video","text":"视频文案","media_urls":["https://video.mp4"],"account_id":123}'
```

**本地文件上传（multipart，服务端传 OSS 后发布）**

```bash
curl -X POST https://域名/api/v1/external_resources \
  -H "Authorization: Bearer $TOKEN" \
  -F "theme=某主题" \
  -F "media_type=image" \
  -F "text=图文说明" \
  -F "account_id=123" \
  -F "media_files[]=@/path/img1.png" \
  -F "media_files[]=@/path/img2.png"
```

> 说明：`media_files[]` 走服务端中转，适合**图片等小文件**。视频等大文件建议走下面的「OSS 直传」，绕开 nginx 大小限制。

**视频直传（大文件，绕开 nginx，推荐视频用）**

```bash
# 1. 拿直传凭证
curl -X POST "https://域名/api/v1/publish/upload_signature" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"filename":"video.mp4"}'

# 2. 用返回的 key/policy/signature/endpoint 直传 OSS（不经过 account_sys）
curl -X POST "https://account-agic.oss-cn-hongkong.aliyuncs.com" \
  -F "key=external/xxx.mp4" \
  -F "OSSAccessKeyId=xxx" \
  -F "policy=xxx" \
  -F "signature=xxx" \
  -F "file=@/path/video.mp4"

# 3. external_resources 传 media_urls 填 key
curl -X POST https://域名/api/v1/external_resources \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"theme":"某主题","media_type":"video","text":"视频文案","account_id":123,"media_urls":["external/xxx.mp4"]}'
```

---

## 7. 查询任务状态与结果

### GET /api/v1/external_resources/:id

按 `resource_id` 查询资源及其下所有发布任务的状态与发布结果。

**请求头**

```
Authorization: Bearer <token>
```

**成功返回（200）**

```json
{
  "code": 200,
  "msg": "success",
  "data": {
    "id": 1,
    "theme": "某主题",
    "source": "grok_bot",
    "media_type": "image",
    "text": "图文说明",
    "media_urls": ["https://img1.png"],
    "platforms": ["twitter"],
    "status": "queued",
    "created_at": "2026-11-13T10:00:00.000Z",
    "tasks": [
      {
        "id": 1,
        "task_uuid": "uuid",
        "platform": "twitter",
        "media_type": "image",
        "media_urls": ["https://img1.png"],
        "status": "success",
        "failure_count": 0,
        "error_msg": null,
        "account_id": 123,
        "browser_id": null,
        "start_at": "2026-11-13T10:00:01.000Z",
        "actual_publish_time": "2026-11-13T10:00:05.000Z",
        "created_at": "2026-11-13T10:00:00.000Z",
        "logs": [
          { "publish_channel": "x_api", "status": "success", "error_msg": null, "run_at": "2026-11-13T10:00:05.000Z" }
        ]
      }
    ]
  }
}
```

**失败返回（404）**

```json
{ "code": 404, "msg": "资源不存在：xxx" }
```

**字段说明**

- `tasks[].status`：`pending` / `waiting_publish` / `executing` / `success` / `failed` / `claimed`
- `tasks[].logs`：该任务关联的发布日志，`publish_channel` 为实际发布渠道（如 `x_api`）
- `media_urls`（顶层与 `tasks[]` 内）：已解析为可直接访问的链接（OSS key 会动态拼成签名 URL，公网 URL 原样返回）
- `actual_publish_time`：发布成功时间，失败时为 null；失败原因见 `error_msg`

---

## 8. 需要重点核对的行为点

1. **theme 不自动创建**：不存在直接报错。
2. **立即发布是异步的**：接口返回 `immediate: true` + `task_ids` 时，发布可能尚未完成。图文/纯文字在后台线程同步发推，视频是异步分块上传（轮询回写），发布结果在任务详情页 / TaskLog 查。
3. **指定账号时 `platforms` 被忽略**：目标平台固定取账号自身平台。
4. **发布渠道按「平台 + 媒体形态」路由**：
   - `twitter`：`image`/`text` → `x_api`；`video` → 浏览器 / `x_api`
   - `facebook`/`tiktok`/`youtube`/`instagram`：`video` → 浏览器 / `postforme` / `postpeer`；`image`/`text` → `postforme` / `postpeer`（浏览器暂不支持图文）
   - 立即发布时账号未授权对应渠道会失败（错误落到任务 `error_msg`）
5. **立即发布不限每日一条**：传 `account_id` 的「立即发布」只要调用就发，不受「同账号每日一条」限制；只有「存储待调度」走系统定时分配时才保留每日一条防重复。
6. **`media_urls` 支持三种来源**：公网可下载 URL、`media_files[]` 上传生成的 OSS key、或 OSS 直传后拿到的 key（如 `external/xxx.mp4`）。OSS key 发布时系统动态生成带签名的可访问链接（不固化带有效期的签名 URL）。
