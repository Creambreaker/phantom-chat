# Phantom Chat（怪盗密信）项目规划与开发规范

> 本文档为独立项目 `D:\Phantom Chat` 的根级规范文档，与 Antigravity 自动发现的工作区 Skill [`.agents/skills/phantom-chat/SKILL.md`](.agents/skills/phantom-chat/SKILL.md) 保持同步。原「国王游戏」旧规范已完整归档至 `C:\Users\26425\Downloads\KingsGame_Archive\`。

---

## 1. 项目定位与目标
- **场景定位**：面向 10~50 人熟人小圈子的私密公共聊天室，同时作为前后端 + WebSocket + 云服务器部署的全栈练手项目。
- **端形态**：
  - **Android 原生体验**：Flutter 客户端（`app/`），APK 直接分发。
  - **免备案 Web 互通端**：FastAPI 同端口内置 P5 风格单页应用（`backend/web/`），无域名备案时直接通过 `http://<公网IP>:8000` 即可供 iOS Safari 与电脑浏览器访问。
- **美术规范**：
  - 沿用 **P5 高对比红（`#E60012`）/ 黑（`#111111`）/ 白（`#FFFFFF`）+ 面板炭黑（`#1C1C1C`）** 几何斜切设计。
  - 离线打包 SIL OFL 开源艺术字体：`Anton-Regular.ttf`（英文/数字/徽章）与 `ZCOOLQingKeHuangYou-Regular.ttf`（站酷庆科黄油体中文艺术体）。
  - **版权红线**：100% 原创矢量/代码绘制，严禁使用任何原版游戏素材、角色立绘或商标。

## 2. 功能规格（v1.4 已实现）
1. **注册式账号体系与服务器安全治理**：用户名（3~24 位字母/数字/下划线）+ 密码（`PBKDF2-HMAC-SHA256` 随机盐哈希）+ 昵称，支持可选入群邀请码（数据库 `app_settings` 动态开关）、修改密码（自动吊销其他旧会话）、认证与消息双限流、WS 心跳超时清理；默认初始化管理员账号 `0000`（昵称 `KING`）。
   - **反代与防扫描加固**：默认 `PHANTOM_TRUST_PROXY_HEADERS=0`（直连公网严格使用 `request.client.host`，堵死伪造 `X-Forwarded-For` 绕过限流）；预留 Nginx 代理接口（`PHANTOM_TRUST_PROXY_HEADERS=1` + `PHANTOM_TRUSTED_PROXY_IPS` + `PHANTOM_ROOT_PATH`）；内置 `/robots.txt`、安全响应头（`nosniff` / `SAMEORIGIN` / `no-referrer` / `noindex`）与生产关闭 Swagger 文档开关（`PHANTOM_DISABLE_DOCS=1`）；部署套件内置 `fail2ban`、`nginx-phantom-chat.conf.template`（冷门高位端口 + 边缘限流 + `444` 静默丢弃扫描路径）与 `.env.example`。
2. **自定义资料与孤儿清理**：登录后随时修改昵称与上传头像（服务端 Pillow 居中裁切为 `256×256` JPEG，更换时自动清理旧头像孤儿文件），并通过 WebSocket 广播 `profile_updated` 实时同步全员聊天流。
3. **唯一公共聊天室与核心互动（Phase 1）**：
   - 实时文字与多选图片收发（每张图片独立一条气泡且不带配文，App 端支持相册多选与拍照直发）；图片自动纠偏 EXIF 并生成 `480px` 缩略图与 `1600px` 高清图。
   - 消息引用回复（`reply_to_id` + 点击引用跳转高亮）、限时撤回（`recalled_at`，默认 120s，管理员不受限）、`@提及成员`（成员补全 + 高亮 + `@我` 徽章）、5 分钟时间分隔线、上翻历史时的悬浮「↓ N 条新消息 / 有人@你」回底胶囊。
4. **后台触达与提醒（Phase 2）**：
   - Android 端（包名 `com.phantomchat.app`）集成纯震动前台保活服务（WS + HTTP 轮询兜底、15s 前台租约、无响铃 2 段纯震动、前台 80ms 轻震动、全部/仅 `@我` 策略切换与电池优化引导）。
   - Web 端支持浏览器桌面通知（全部 / 仅 `@我`）。
5. **离线清缓存、按需分页历史恢复、图片保存与 Web 专属管理员后台（Phase 3）**：
   - **离线可操作的清缓存与规范化历史恢复**：登录页与设置页均可离线清空本地消息与图片缓存；通过 `clearedBeforeId` / `clearAllPending` 实现，不删除服务器公共数据。「恢复查看服务器历史记录」仅重置本地水位并拉取最新单批（40 条），更早记录通过顶部按需逐页加载（服务端 `GET /api/messages` 严格校验 `limit ∈ [1, 100]`）。
   - **图片自定义保存与过期占位**：全屏缩放预览并保存到相册 `PhantomChat`；已被自动清理的过期图片在 Web / Flutter 双端渲染 P5 风格「图片已过期自动清理」不可点击占位块，保留引用与时间线。
   - **Web 专属管理员后台**：仅在 Web 端对 `role == "admin"` 账号可见，支持系统概况统计（含磁盘空间）、邀请码管理、注册用户搜索/编辑/重置密码/封禁/删除，以及**「存储与自动清理」**标签页（磁盘/配额进度条、策略热更新、手动清理与 `VACUUM`）；Flutter App 不含管理员后台。
6. **自动存储治理与 40GB 云服务器防爆盘（v1.4）**：
   - 后端 `backend/app/storage.py` 实现 6 步定时/手动清理流水线：**180 天文字消息保留**（`0` 关闭，先解绑 `reply_to_id` 再分批删文）、**90 天图片优雅过期**（清空媒体 URL 保留消息与回复）、**10 GB `uploads/` 配额 FIFO**（超限清理至 90% 低水位）、**4 GB 剩余磁盘紧急清理**与 **1 GB 硬熔断**（上传图片返回 HTTP `507`，纯文字聊天不受影响）、**孤儿文件 GC**（10 分钟保护窗口）、**SQLite WAL `TRUNCATE` + 条件/手动 `VACUUM`**。
   - 策略首次启动从 `PHANTOM_STORAGE_*` 环境变量写入 `app_settings`，后续以管理员后台热修改为准；Ubuntu 部署脚本 `setup_ubuntu.sh` 幂等配置 `journald` 日志上限（`SystemMaxUse=300M`、`MaxRetentionSec=14day`）。

## 3. 数据持久化与接口契约
- **SQLite 数据库**：`backend/data/chat.db`（WAL 模式，自动迁移旧库，含 `idx_messages_created_at` 索引），包含 4 张表：`users`（含 `role`、`is_banned`）、`sessions`、`messages`（含 `reply_to_id`、`mentions`、`recalled_at`）、`app_settings`（含 `invite_code` 与 `storage_*` 策略）。
- **上传文件目录**：`backend/data/uploads/avatars/` 与 `backend/data/uploads/images/`。
- **REST 接口**：`/api/health`、`/api/config`、`/api/auth/{register,login,logout}`、`/api/me`、`/api/me/{profile,avatar,password}`、`/api/members`、`/api/online`、`/api/messages`（`limit ∈ [1, 100]`）、`/api/messages/{text,image}`（磁盘硬熔断返回 `507`）、`/api/messages/{id}/recall`，以及管理员接口 `/api/admin/{settings,stats,users,storage,storage/cleanup}`。
- **WebSocket**：`/ws?token=<token>`，事件类型包括 `init`、`presence`、`message`、`message_recalled`、`profile_updated`、`user_deleted`、`error`、`ping`/`pong`。

## 4. 后续迭代路线图（v2.0 进阶扩展）
- **Phase 4（v2.0）**：多话题频道（Rooms）、聊天搜索与图库视图、自定义贴纸，以及绑定域名后的 Nginx/Caddy HTTPS/WSS 与 Web PWA 支持。
