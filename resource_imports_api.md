# 通用资源导入接口文档

本文档供外部 Agent / 脚本直接调用，用于把视频资源通过 API 上传到系统、按主题储备资源，之后由系统调度分配给账号发布。

## 基本信息

| 项 | 说明 |
|---|---|
| 服务地址 | `https://agweb.juzhiic.com`（示例，实际按部署域名替换） |
| 认证方式 | Bearer Token（`Authorization: Bearer <token>`） |
| Token 有效期 | 管理员登录 token：24 小时；长期 API Token：长期有效 |
| Content-Type | `application/json` |

---

## 认证方式（二选一）

### 方式 A：长期 API Token（推荐给 Agent，无需密码）

服务器环境变量配置 `AGENT_API_TOKEN` 后，Agent 可直接用它调用，**不需要管理员密码**：

```
Authorization: Bearer <AGENT_API_TOKEN>
```

- 长期有效，不会 24 小时过期；
- 在服务器 `.env` 中配置，不暴露管理员密码；
- 轮换时改 `.env` 并重启即可。

生成一个随机 token：

```bash
ruby -rsecurerandom -e "puts SecureRandom.hex(32)"
```

把输出配置到服务器 `.env`：

```bash
AGENT_API_TOKEN=<上面生成的随机串>
```

### 方式 B：管理员登录 Token（需要密码）

见下方「1. 获取 Token（鉴权）」。

---

## 1. 获取 Token（鉴权）

先登录获取 token，后续所有接口都要带这个 token。

### 请求

```
POST /api/v1/auth/login
Content-Type: application/json
```

```json
{
  "email": "api_user@text.com",
  "password": "apizaq12wsx"
}
```

### 响应

```json
{
  "code": 200,
  "msg": "登录成功",
  "data": {
    "token": "<JWT 风格 token>",
    "expires_in": 86400
  }
}
```

### 说明

- `email` / `password` 是API账号。
- 登录失败返回 `{"code": 401, "msg": "邮箱或密码错误"}`。
- 后续请求统一携带请求头：`Authorization: Bearer <token>`。

---

## 2. 获取 OSS 上传凭证（可选）

如果视频已经有公网 URL，可直接跳过这步、走第 3 步。若需要先上传本地视频文件到 OSS，则先调本接口拿直传凭证。

### 请求

```
POST /api/v1/resources/upload_signature
Authorization: Bearer <token>
Content-Type: application/json
```

```json
{
  "mode": "muse",
  "filename": "my_video.mp4"
}
```

### 参数

| 参数 | 必填 | 说明 |
|---|---|---|
| `mode` | 是 | 资源队列标识（工作模式 key，如 `muse`） |
| `filename` | 否 | 原始文件名，用于提取扩展名生成 key |

### 响应

```json
{
  "code": 200,
  "msg": "success",
  "data": {
    "bucket": "account-agic",
    "key": "external/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx.mp4",
    "endpoint": "https://account-agic.oss-cn-hongkong.aliyuncs.com",
    "accessKeyId": "<accessKeyId>",
    "policy": "<base64 policy>",
    "signature": "<signature>",
    "expire": 1734345600
  }
}
```

### 直传 OSS 步骤

拿到凭证后，用 multipart/form-data 把文件 POST 到 `endpoint`：

```bash
curl -X POST "https://account-agic.oss-cn-hongkong.aliyuncs.com" \
  -F "key=external/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx.mp4" \
  -F "OSSAccessKeyId=<accessKeyId>" \
  -F "policy=<policy>" \
  -F "signature=<signature>" \
  -F "file=@/path/to/my_video.mp4"
```

上传成功后，视频的公网 URL 为：

```
https://account-agic.oss-cn-hongkong.aliyuncs.com/external/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx.mp4
```

把上面这个 URL 作为下一步的 `media_url`。

---

## 3. 上传视频资源（储备资源）

把视频 URL 提交到系统，按主题创建待发布任务（`pending`），之后由系统调度自动分配账号发布。

### 请求

```
POST /api/v1/resources
Authorization: Bearer <token>
Content-Type: application/json
```

```json
{
  "mode": "muse",
  "theme": "主题名称",
  "media_url": "https://account-agic.oss-cn-hongkong.aliyuncs.com/external/xxx.mp4",
  "title": "发布标题（可选）",
  "description": "视频描述（可选）"
}
```

### 参数

| 参数 | 必填 | 说明 |
|---|---|---|
| `mode` | 是 | 资源队列标识（工作模式 key，如 `muse`） |
| `theme` | 是 | 主题名，须已存在于系统 Theme 表 |
| `media_url` | 是 | 视频公网 URL（须可被第三方/机器端下载） |
| `title` | 否 | 发布标题 |
| `description` | 否 | 视频描述 |

### 响应

```json
{
  "code": 200,
  "msg": "success",
  "data": {
    "mode": "muse",
    "created_count": 3,
    "task_ids": [101, 102, 103],
    "platforms": ["twitter", "youtube", "instagram"]
  }
}
```

- `created_count`：实际创建的任务条数（每个平台一条）。
- `task_ids`：创建的任务 ID 列表。
- `platforms`：实际创建任务的平台列表。

### 平台规则

- 若该主题在对应工作模式（`mode`）下有「正常」账号：只在有账号的平台各建一条任务。
- 若一个账号都没有：默认在除 facebook 外的四个平台各建一条（`twitter` / `youtube` / `instagram` / `tiktok`）。

---

## 完整调用流程（供 AI Agent）

```text
1. 登录
   POST /api/v1/auth/login  → 拿 token

2.（可选，视频无公网 URL 时）拿上传凭证
   POST /api/v1/resources/upload_signature  → 拿 bucket/key/policy/signature

3.（可选）直传文件到 OSS
   POST <endpoint> (multipart)  → 拿公网 URL

4. 上传视频资源
   POST /api/v1/resources  → 拿到 task_ids，任务进入待发布队列
```

最小调用（视频已有公网 URL）：

```text
login → resources
```

---

## 错误码说明

| HTTP 状态 | code | 含义 |
|---|---|---|
| 401 | 401 | 未登录 / Token 无效或过期 / 邮箱密码错误 |
| 400 | 400 | 参数错误（见 `msg` 具体说明） |
| 200 | 200 | 成功 |

常见的 `msg`（400）：

- `mode 必填（工作模式 key，如 muse）`
- `资源队列不存在：xxx`
- `该资源队列不支持导入：xxx`
- `theme 必填`
- `theme 不存在：xxx`
- `media_url 必填`

---

## 扩展说明（后续新增资源队列）

新增一个「上传型」资源队列，只需在系统 `config/work_modes.yml` 中新增一条并标记 `importable: true`，接口无需改动即可支持新的 `mode`。

所有上传型队列遵循统一字段约定：

- `theme` + `media_url` + `title` + `description` + `platform` + `status`。

上传的视频文件统一存储到香港 OSS `account-agic/external/`。
