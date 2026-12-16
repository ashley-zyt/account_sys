# 外部直发 API 说明

域名：agweb.juzhiic.com，email:api_user@text.com, password:apizaq12wsx

依赖本系统 `account_id` 直接发布，外部 agent 本地做完视频/图片后调用。文字、图文、视频都支持，按账号已授权渠道自动路由。

本地文件**不经过 account_sys / nginx**，统一「先直传 OSS，再传 key 发布」。

## 1. 鉴权

```
POST /api/v1/auth/login
{ "email": "管理员邮箱", "password": "密码" }
```

返回 `data.token`，后续请求头带 `Authorization: Bearer <token>`。

## 2. OSS 直传（先上传本地文件）

### 2.1 拿直传凭证

```
POST /api/v1/publish/upload_signature
Authorization: Bearer <token>
Content-Type: application/json

{ "filename": "video.mp4" }   // 可选，用于提取扩展名；不传也行
```

返回：

```json
{
  "code": 200,
  "msg": "success",
  "data": {
    "bucket": "account-agic",
    "key": "external/550e8400-e29b-41d4-a716-446655440000.mp4",
    "endpoint": "https://account-agic.oss-cn-hongkong.aliyuncs.com",
    "accessKeyId": "xxx",
    "policy": "xxx",
    "signature": "xxx",
    "expire": 1789000000
  }
}
```

### 2.2 直传 OSS（不经过 account_sys）

用上面返回的字段，把本地文件 `POST` 到 `endpoint`：

```bash
curl -X POST "https://account-agic.oss-cn-hongkong.aliyuncs.com" \
  -F "key=external/550e8400-e29b-41d4-a716-446655440000.mp4" \
  -F "OSSAccessKeyId=xxx" \
  -F "policy=xxx" \
  -F "signature=xxx" \
  -F "file=@/path/video.mp4"
```

上传成功（HTTP 204/200）后，记住 `key`（如 `external/xxx.mp4`），下一步发布用它。

## 3. 直发接口

```
POST /api/v1/publish
Authorization: Bearer <token>
Content-Type: application/json
```

### 入参

| 字段 | 类型 | 必填 | 说明 |
|---|---|---|---|
| `account_id` | integer | 是 | 本系统账号 ID |
| `media_type` | string | 是 | `video` / `image` / `text` |
| `text` | string | 条件 | 正文（`text` 形态必填；X 推文 / 其他平台 caption） |
| `title` | string | 否 | 标题（YouTube 用，缺省用 text 截断） |
| `description` | string | 否 | 描述（YouTube 用；postpeer 无独立字段，会并入正文） |
| `media_urls` | array | 条件 | OSS key 或公网 URL（`image` 1~4 个 / `video` 1 个 / `text` 空） |

> `media_urls` 直接填第 2 步拿到的 `key`（如 `external/xxx.mp4`），也可以填公网可下载的完整 URL。

### 渠道路由

| 账号平台 | 渠道 |
|---|---|
| twitter | `x_api` |
| facebook/youtube/tiktok/instagram | `postforme`（优先）→ `postpeer` |

账号无对应渠道授权时，直接返回错误（不发布）。

### 返回

成功：`{ "code": 200, "msg": "发布成功" }`（X 视频为「已提交 X 视频上传，异步发布中」）

失败：`{ "code": 400/502, "msg": "具体原因" }`

每次直发都会落一条 `direct_publish_log` 记录（账号/平台/形态/渠道/内容/结果），可追溯。

## 4. 完整示例（视频直发）

```bash
# 1. 拿直传凭证
curl -X POST "https://域名/api/v1/publish/upload_signature" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"filename":"video.mp4"}'

# 2. 直传 OSS（用返回的 key/policy/signature/endpoint）
curl -X POST "https://account-agic.oss-cn-hongkong.aliyuncs.com" \
  -F "key=external/xxx.mp4" \
  -F "OSSAccessKeyId=xxx" \
  -F "policy=xxx" \
  -F "signature=xxx" \
  -F "file=@/path/video.mp4"

# 3. 发布（media_urls 传 key）
curl -X POST "https://域名/api/v1/publish" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"account_id":940,"media_type":"video","title":"视频标题","description":"视频描述","media_urls":["external/xxx.mp4"]}'
```

**图文（多图）**：第 2 步每张图直传一次拿到多个 key，第 3 步 `media_urls` 传多个 key 数组。

**纯文字（X 推文）**：跳过第 2 步，直接第 3 步 `media_type=text` + `text`。

## 5. 平台字段映射

| 字段 | x_api（twitter） | postforme | postpeer |
|---|---|---|---|
| text | 推文 | caption | content |
| title | 忽略 | `platform_configurations.youtube.title` | `platformSpecificData.youtube.title` |
| description | 忽略 | `platform_configurations.youtube.description` | 并入 content |

## 6. 注意

1. **视频走 x_api 是异步**：上传成功即返回「已提交上传」，发推由 X 侧转码后异步完成，结果回写 `direct_publish_logs`。
2. **本地文件先直传 OSS**：目录 `account-agic/external/`，文件名由服务端生成 UUID（避免重复）。发布后系统会自动删除对应 OSS 文件：`x_api`（twitter）发布完立即删；`postforme`/`postpeer` 延迟 1 小时删（等第三方异步下载完）。
3. **`media_urls` 填 OSS key 或公网 URL**：key 会在发布时动态生成香港签名链接再下载。
4. **postpeer 无独立 description**：YouTube 的 description 会并入 `content`。
5. **image 最多 4 张**（X 单条推限制）。
