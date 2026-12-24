# Phantom Chat（怪盗密信 v1.4）— P5 艺术风格私密公共聊天室

轻量化全栈项目：**Python FastAPI + SQLite + WebSocket 后端（内置 P5 风格 Web 聊天端）+ Flutter Android 客户端（v1.4.0）**。

---

## 一、核心功能
- **注册式账号与安全治理**：用户名 + 密码注册/登录（支持可选入群邀请码与修改密码），登录后随时修改**昵称**与上传**自定义头像**（服务端自动裁切为 `256×256`、清理旧头像并全员实时同步）。
- **唯一公共聊天室与互动增强**：实时收发文字与**多选图片**（每张图片独立一条消息、无配文，App 端支持相册多选与拍照），支持**引用回复与点击跳转高亮**、**限时撤回**、**`@提及成员`补全与高亮**、**5 分钟时间分隔线**与**未读回底胶囊**。
- **在线成员与历史记录**：实时查看在线用户列表（同账号多端在线自动去重），支持游标分页上拉加载更早历史、断线重连自动补拉漏消息。
- **后台纯震动保活与 Web 桌面通知**：Android 端（`com.phantomchat.app`）支持纯震动前台保活提醒（无响铃，可选全部消息或仅 `@我`，含前台租约与电池优化引导）；Web 端支持浏览器桌面通知。
- **离线清缓存、按需分页历史恢复、图片保存与 Web 管理员后台**：
  - 登录页与设置页均支持**离线一键清除本机历史记录与图片缓存**（不影响服务器公共数据）；点击「恢复查看服务器历史记录」仅重置本地清除水位并拉取最新单批（40 条），更早记录通过顶部按需逐页加载（服务端严格校验 `limit ∈ [1, 100]`）。
  - 点击聊天图片进入全屏缩放预览，手动一键保存高清图至手机系统相册 `PhantomChat`；已过期清理的图片在双端展示 P5 风格「图片已过期自动清理」不可点击占位块，保留引用与时间线。
  - **Web 专属管理员后台**（仅 `role == "admin"` 账号可见，默认初始化账号 `0000` / 昵称 `KING`）：支持系统概况（含磁盘剩余空间）、邀请码开关、注册用户编辑/重置密码/封禁/删除，以及**「存储与自动清理」**控制面板（磁盘与配额进度条、策略热更新、手动清理与数据库 `VACUUM`）。
- **自动存储治理与 40GB 服务器防爆盘**：
  - 内置周期巡检清理流水线（默认 60 分钟）：**180 天文字消息保留**（`0` 可关闭，删文前先解绑 `reply_to_id`）、**90 天图片优雅过期**（清空媒体字段保留时间线与回复）、**10 GB `uploads/` 配额 FIFO**（超限清理至 90% 低水位）、**4 GB 剩余磁盘紧急兜底清理**与 **1 GB 硬熔断保护**（上传图片返回 HTTP `507`，不影响纯文字聊天）、**孤儿文件 GC**（保留 10 分钟内新文件），以及 **SQLite WAL `TRUNCATE` + 条件/手动 `VACUUM`**。
  - Ubuntu 一键部署脚本自动配置 `systemd-journald` 日志上限（`SystemMaxUse=300M`、`MaxRetentionSec=14day`），防止系统日志挤占磁盘。
- **免备案支持与服务器安全防御**：FastAPI 同端口内置 P5 风格 Web 聊天端，支持冷门高位端口部署；内置受信任代理白名单（默认直连忽略伪造 `X-Forwarded-For` 防限流绕过，接入 Nginx 后自动信任本机代理头）、`/robots.txt` 与反索引安全响应头、生产关闭 `/docs` 开关，以及配套 Nginx 防扫描 `444` 模板与 `fail2ban` 一键部署脚本。

---

## 二、项目完整目录结构

```text
D:\Phantom Chat\
├── .agents\
│   └── skills\
│       └── phantom-chat\
│           ├── SKILL.md                  # Antigravity 自动发现的工作区 Skill（开发与运维手册）
│           └── scripts\
│               └── inspect_db.py         # 只读查看后台用户、登录会话、聊天记录与图片占用的脚本
├── backend\                              # Python FastAPI 服务端
│   ├── app\
│   │   ├── config.py                     # 端口、数据目录、图片压缩尺寸与体积上限配置
│   │   ├── auth.py                       # 用户名/密码校验、PBKDF2-HMAC-SHA256 哈希、Token 生成
│   │   ├── db.py                         # SQLite (WAL) 数据访问层（users / sessions / messages）
│   │   ├── media.py                      # Pillow 图片校验、EXIF 纠偏、头像裁切与聊天缩略图生成
│   │   ├── storage.py                    # 自动存储治理引擎（90d 过期图片、180d 删文、10GB FIFO、4GB/1GB 熔断、孤儿 GC、WAL/VACUUM）
│   │   ├── ws_manager.py                 # WebSocket 连接池、多端去重在线统计与全员广播
│   │   └── main.py                       # FastAPI 路由入口、/ws 通道、/uploads 与 / 网页端托管
│   ├── web\                              # 内置 P5 风格 Web 聊天页（免构建，iOS Safari / PC 通用）
│   │   ├── index.html                    # 页面结构（登录/注册/聊天/在线/资料/设置/管理员后台/大图预览）
│   │   ├── style.css                     # P5 红黑斜切样式 + 离线 @font-face 艺术字体
│   │   ├── admin.js                      # 仅 Web 端管理员可见的系统概况、邀请码、用户管理与「存储与自动清理」模块
│   │   ├── app.js                        # REST + WebSocket 前端逻辑、Phase 1~3 互动、桌面通知与离线清缓存
│   │   └── fonts\                        # 供 Web 端加载的开源艺术字体（Anton + 站酷庆科黄油体）
│   ├── data\                             # 【后台持久化数据与上传缓存目录】（首次启动后端后自动创建）
│   │   ├── chat.db                       # SQLite 主数据库（含 users / sessions / messages 三张表）
│   │   ├── chat.db-wal / chat.db-shm     # SQLite WAL 写入日志缓存（服务运行期间自动维护）
│   │   └── uploads\
│   │       ├── avatars\                  # 用户自定义头像（u<用户ID>_<随机串>.jpg，256×256）
│   │       └── images\                   # 聊天图片原图（<id>.jpg）与缩略图（<id>_thumb.jpg）
│   ├── deploy\                           # Ubuntu 轻量云服务器一键部署与安全加固套件
│   │   ├── .env.example                  # 生产环境变量模板（直连高位端口 / Nginx 反代双模式）
│   │   ├── nginx-phantom-chat.conf.template # Nginx 反代模板（高位端口、限流、444 静默丢弃扫描）
│   │   ├── setup_ubuntu.sh               # 自动建虚拟环境、限 journald 300M/14d、装 fail2ban、可选配 Nginx 并注册 systemd
│   │   ├── phantom-chat.service          # systemd 后台常驻守护单元（支持 .env 动态覆盖）
│   │   └── DEPLOY_GUIDE.md               # v1.4 云服务器部署、40GB 存储治理、安全加固与 Nginx 接入指南
│   ├── tests\
│   │   └── test_chat.py                  # 后端 pytest 自动化测试
│   ├── .venv\                            # 本地 Python 虚拟环境
│   ├── requirements.txt                  # Python 依赖清单
│   └── run_server.ps1                    # Windows 本地一键启动后端脚本
├── app\                                  # Flutter Android 客户端
│   ├── assets\
│   │   └── fonts\                        # 打包进 APK 的离线开源艺术字体
│   │       ├── Anton-Regular.ttf         # 英文/数字/徽章艺术粗体（P5Display）
│   │       └── ZCOOLQingKeHuangYou-Regular.ttf # 中文艺术黑体（P5ArtCN）
│   ├── lib\
│   │   ├── main.dart                     # 应用入口与登录态自动恢复路由
│   │   ├── models\
│   │   │   └── chat_models.dart          # ChatUser / ChatMessage 模型、URL 归一化与清除点过滤
│   │   ├── services\
│   │   │   ├── api_client.dart           # HTTP REST 客户端（认证/配置/资料/改密/成员/分页/多图/撤回）
│   │   │   ├── ws_client.dart            # WebSocket 长连接、25s 心跳与指数退避自动重连
│   │   │   ├── local_store.dart          # SharedPreferences 本地缓存、离线清除点、保活设置与图片缓存清理
│   │   │   ├── notification_service.dart # Android 纯震动通知通道与硬件马达回退（无响铃）
│   │   │   └── background_alert_service.dart # Android 前台保活服务（WS + HTTP 轮询 + 15s 前台租约）
│   │   ├── theme\
│   │   │   ├── p5_theme.dart             # P5 红黑白配色与艺术字体 TextStyle
│   │   │   └── p5_widgets.dart           # 斜切气泡 Clipper、倾斜头像、硬边卡片与暗纹背景
│   │   └── screens\
│   │       ├── auth_screen.dart          # 登录/注册（含邀请码探活与离线清缓存）与服务器地址配置页
│   │       ├── chat_screen.dart          # 公共聊天室主界面（引用/撤回/@提及/多选发图+拍照/保活生命周期）
│   │       ├── chat_widgets.dart         # 聊天气泡、时间分隔线、撤回条、引用预览、@弹窗与未读回底胶囊
│   │       ├── sheets.dart               # 在线成员、个人资料、纯震动保活/改密/离线清缓存设置面板
│   │       └── image_viewer_screen.dart  # 全屏缩放预览与保存到手机相册（PhantomChat）
│   ├── test\                             # Flutter 单元与组件测试
│   ├── android\                          # Android Gradle 与 Manifest 配置
│   └── pubspec.yaml                      # Flutter 依赖与字体声明
├── phantom-chat-v1.apk                   # 已编译好的 Android Release 安装包
├── skill.md                              # 项目根级规划与开发规范（与 .agents Skill 同步）
└── README.md                             # 本说明文档
```

> 原「国王游戏」旧项目文档、表结构与已验证的纯震动保活代码均已归档至：`C:\Users\26425\Downloads\KingsGame_Archive\`。

---

## 三、后台用户数据与缓存存储位置及查看方法

### 1. 数据存放路径一览

| 数据类别 | 本地开发路径（Windows） | 轻量云服务器路径（Ubuntu） | 说明 |
| :--- | :--- | :--- | :--- |
| **用户与聊天数据库** | `D:\Phantom Chat\backend\data\chat.db` | `/opt/phantom-chat/data/chat.db` | SQLite 单文件数据库，含全部注册用户、登录会话与聊天消息 |
| **用户自定义头像** | `D:\Phantom Chat\backend\data\uploads\avatars\` | `/opt/phantom-chat/data/uploads/avatars/` | 居中裁切后的 `256×256` JPEG 头像，可直接双击预览 |
| **聊天室图片文件** | `D:\Phantom Chat\backend\data\uploads\images\` | `/opt/phantom-chat/data/uploads/images/` | 每张图存两份：高清图 `<id>.jpg` 与缩略图 `<id>_thumb.jpg` |

### 2. `chat.db` 四张核心表结构
- **`users`（注册用户表）**：`id`、`username`（登录账号，小写唯一）、`password_hash`（加盐哈希，不存明文密码）、`nickname`（当前昵称）、`avatar_url`（头像路径）、`role`（`member` / `admin`）、`is_banned`（封禁标记）、`created_at`（注册毫秒时间戳）。
- **`sessions`（活跃登录会话表）**：`token`、`user_id`、`created_at`（退出登录、修改密码或封禁时清理）。
- **`messages`（公共聊天记录表）**：`id`、`user_id`、`msg_type`（`text` 或 `image`）、`content`、`image_url`、`thumb_url`、`image_w`、`image_h`、`reply_to_id`、`mentions`、`recalled_at`、`created_at`。
- **`app_settings`（系统配置表）**：`key` / `value`（如动态入群邀请码 `invite_code` 与自动存储治理策略 `storage_*` 配置）。

### 3. 一键命令行查看后台用户与聊天数据（推荐，免装额外软件）
项目已内置只读巡检脚本 [inspect_db.py](.agents/skills/phantom-chat/scripts/inspect_db.py)，在 PowerShell 直接运行即可打印所有注册用户、当前登录会话数、最近聊天记录与图片磁盘占用：

```powershell
# 查看本地后端数据（默认显示最近 15 条消息）
& "D:\Phantom Chat\backend\.venv\Scripts\python.exe" "D:\Phantom Chat\.agents\skills\phantom-chat\scripts\inspect_db.py"

# 指定显示最近 50 条消息
& "D:\Phantom Chat\backend\.venv\Scripts\python.exe" "D:\Phantom Chat\.agents\skills\phantom-chat\scripts\inspect_db.py" --limit 50
```

### 4. 图形界面查看 SQLite 数据库（可选）
- 可下载免费工具 **DB Browser for SQLite**（或 VS Code 插件 *SQLite Viewer*），直接打开 `D:\Phantom Chat\backend\data\chat.db` 浏览和筛选 `users` / `sessions` / `messages` 表。
- 如部署在云服务器，可通过 `scp root@<公网IP>:/opt/phantom-chat/data/chat.db .` 把数据库拉回本机离线查看或备份。

### 5. 客户端本地缓存说明（Android / Web）
- **Android 端**：保存在应用私有目录的 `SharedPreferences`（键名：`phantom_server_url`、`phantom_auth_token`、`phantom_user_json`、`phantom_cleared_before_id`、`phantom_cached_messages`）以及应用临时图片缓存目录；在 App 内点击「设置 → 清除本机历史聊天记录（清缓存）」会立刻清空本地缓存与图片缓存，但**不会删改后端 `chat.db` 中的任何用户或消息数据**。
- **Web 端**：保存在浏览器 `localStorage`（`phantom_chat_token`、`phantom_chat_cleared_before_id`）。

---

## 四、本地快速启动与联调

1. **启动 Python 后端**：
   ```powershell
   cd "D:\Phantom Chat\backend"
   .\run_server.ps1
   ```
2. **PC 网页端测试**：浏览器访问 `http://127.0.0.1:8000` 注册账号 A。
3. **Android 手机测试**：打开已安装的 **Phantom Chat**（或安装根目录下的 `phantom-chat-v1.apk`），服务器地址填入 `<笔记本局域网IP>:8000`，注册账号 B 即可实时双向收发文字与图片。
4. **云服务器公网部署**：详见 [backend/deploy/DEPLOY_GUIDE.md](backend/deploy/DEPLOY_GUIDE.md)。
