---
name: phantom-chat
description: >-
  Project runbook and development rules for Phantom Chat (D:\Phantom Chat), a
  P5-styled private public-room chat application with FastAPI + SQLite +
  WebSocket backend, built-in Web client, and Flutter Android app. Use this
  skill whenever developing features, debugging, inspecting SQLite user/chat
  data, running tests, building or ADB-installing APKs, or deploying to Ubuntu
  cloud servers in this workspace.
---

# Phantom Chat 项目开发与运维 Skill（v1.4）

本工作区（`D:\Phantom Chat`）的唯一事实来源为本 Skill 与根目录 [skill.md](../../../skill.md)。

## 1. 产品定位与硬约束
- **当前版本**：`v1.4.0`（后端 FastAPI `1.4.0` + Flutter `1.4.0+5`）。
- **形态**：面向熟人小圈子（约 10~50 人）的**注册式唯一公共聊天室**，支持实时文字与多选图片收发（每图一窗无配文，App 端支持相册多选与拍照）、自定义头像与昵称、引用回复、限时撤回、`@提及`补全与高亮、5 分钟时间分隔、未读回底胶囊、按需分页历史恢复（`GET /api/messages` 严格校验 `limit ∈ [1, 100]`，恢复历史仅拉最新单批 40 条再按需翻页）、在线成员实时列表（多端去重）、离线可操作的本机清历史/清缓存（不影响云端公共记录）、全屏缩放看图并保存到相册 `PhantomChat`（过期图片双端展示不可点击的「图片已过期自动清理」占位块）。
- **双端互通与权限分层**：Flutter Android App（包名 `com.phantomchat.app`）+ FastAPI 同端口内置 Web 聊天页（免备案时通过 `http://<公网IP>:<高位端口>` 即可供 iOS Safari 与 PC 浏览器访问）。**管理员后台仅在 Web 端向 `role == "admin"` 账号开放**（默认初始化管理员 `0000` / 昵称 `KING`），支持系统概况（含磁盘空间）、邀请码开关、注册用户管理（编辑/重置密码/封禁/删除）与**「存储与自动清理」**控制面板；App 端不含管理后台。
- **自动存储治理与 40GB 防爆盘**：
  - 后端 `backend/app/storage.py` 提供周期/手动 6 步清理流水线：默认 **180 天文字消息保留**（`0` 关闭，删文前解绑 `reply_to_id`）、**90 天图片优雅过期**（保留时间线与回复）、**10 GB `uploads/` 配额 FIFO**（清理至 90% 低水位）、**4 GB 剩余磁盘紧急兜底清理**与 **1 GB 硬熔断保护**（图片上传返回 HTTP `507`，纯文字聊天不受影响）、**孤儿文件 GC**（10 分钟保护窗）、**SQLite WAL `TRUNCATE` + 条件/手动 `VACUUM`**；配置通过 `PHANTOM_STORAGE_*` 初始化并支持管理员后台热更新（`/api/admin/storage`、`/api/admin/storage/cleanup`）。
  - Ubuntu 部署脚本 `deploy/setup_ubuntu.sh` 自动配置 `systemd-journald` 日志上限（`SystemMaxUse=300M`、`MaxRetentionSec=14day`）。
- **服务器安全防御与 Nginx 预留**：
  - 默认本地开发/直连模式 `PHANTOM_TRUST_PROXY_HEADERS=0`（忽略伪造 `X-Forwarded-For` 防限流绕过）且保留 `/docs`；
  - 生产环境通过 `.env` 控制 `PHANTOM_DISABLE_DOCS=1`、冷门高位端口与 `fail2ban`；接入 Nginx 时设置 `PHANTOM_HOST=127.0.0.1` + `PHANTOM_TRUST_PROXY_HEADERS=1` + `PHANTOM_TRUSTED_PROXY_IPS=127.0.0.1,::1`，配合 `backend/deploy/nginx-phantom-chat.conf.template` 提供边缘限流与 `444` 静默丢弃扫描。
- **后台保活与通知**：Android 端已接入基于 `flutter_foreground_task` + `flutter_local_notifications` + `vibration` 的**纯震动保活提醒**（无响铃，支持全部新消息 / 仅 `@我` 策略、前台 15s 租约防重复提醒、前台轻震动反馈与电池优化引导）；Web 端支持浏览器桌面通知。
- **视觉与版权红线**：P5 高对比红（`#E60012`）/ 黑（`#111111`）/ 白（`#FFFFFF`）原创几何斜切风格，使用离线打包的开源字体 `Anton-Regular.ttf`（`P5Display`）与 `ZCOOLQingKeHuangYou-Regular.ttf`（`P5ArtCN`）。**严禁引入任何受版权保护的原版游戏素材、立绘或 Logo。**

## 2. 本地 Windows 开发环境与避坑指南
- **Python 虚拟环境**：始终使用 `D:\Phantom Chat\backend\.venv\Scripts\python.exe`（不要用系统全局 `python`）。
- **Flutter / Android 环境变量**（PowerShell 5.1）：
  ```powershell
  $env:PATH = "D:\flutter\bin;D:\Git\cmd;C:\Program Files\Android\Android Studio\jbr\bin;D:\Android\Sdk\platform-tools;$env:PATH"
  $env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
  $env:ANDROID_HOME = "D:\Android\Sdk"
  $env:ANDROID_SDK_ROOT = "D:\Android\Sdk"
  $env:GRADLE_USER_HOME = "D:\Android\.gradle"
  $env:PUB_HOSTED_URL = "https://pub.flutter-io.cn"
  $env:FLUTTER_STORAGE_BASE_URL = "https://storage.flutter-io.cn"
  ```
- **路径与 Flutter CLI 避坑（Flutter 3.50.3）**：
  - 目录已从 `D:\King's Game` 更名为 `D:\Phantom Chat`，不再含单引号 `'`，**无需再通过 `subst K:` 映射盘符**，可直接进入 `D:\Phantom Chat\app` 执行 `flutter analyze` 与 `flutter test`。
  - 目录名含空格，在 PowerShell 5.1 中操作路径时务必用双引号包裹（如 `Set-Location "D:\Phantom Chat\app"`）。
  - 首次切换目录或依赖有变动时先执行一次 `flutter pub get`；日常快速检查可加 `--no-pub --suppress-analytics`，且后台执行务必配置超时监控，防止 `flutter.bat` 在网络/锁文件阶段偶发长时间挂起。
  - 构建 Release APK 如遇残留缓存报错，先在 `D:\Phantom Chat\app` 执行 `flutter clean; flutter pub get` 再构建。
- **OriginOS（vivo / iQOO）ADB 避坑**：查询或卸载包时加上 `--user 0`（如 `adb shell pm list packages --user 0 com.phantomchat.app`），避免触碰系统双开用户 `666` 权限报错。

## 3. 常用验证与运维流程

### 3.1 启动本地服务端
```powershell
cd "D:\Phantom Chat\backend"
.\run_server.ps1
```

### 3.2 查看后台用户数据与缓存占用
运行内置只读巡检脚本 [inspect_db.py](./scripts/inspect_db.py)：
```powershell
& "D:\Phantom Chat\backend\.venv\Scripts\python.exe" "D:\Phantom Chat\.agents\skills\phantom-chat\scripts\inspect_db.py"
```
默认读取 `D:\Phantom Chat\backend\data\chat.db` 与 `uploads/`；也可传入 `--data-dir <路径>` 指定其他数据目录。

### 3.3 自动化测试与构建
1. **后端测试**：
   ```powershell
   & "D:\Phantom Chat\backend\.venv\Scripts\python.exe" -m pytest -v "D:\Phantom Chat\backend\tests\test_chat.py"
   ```
2. **Flutter 静态检查与测试**：
   ```powershell
   Set-Location "D:\Phantom Chat\app"
   flutter analyze --no-fatal-infos
   flutter test -r expanded
   ```
3. **构建 Release APK 并通过 USB 推送安装**：
   ```powershell
   Set-Location "D:\Phantom Chat\app"
   flutter clean; flutter pub get; flutter build apk --release
   Copy-Item "build\app\outputs\flutter-apk\app-release.apk" "D:\Phantom Chat\phantom-chat-v1.apk" -Force
   & "D:\Android\Sdk\platform-tools\adb.exe" install -r -d "D:\Phantom Chat\phantom-chat-v1.apk"
   ```

### 3.4 云服务器部署与安全加固
按 [DEPLOY_GUIDE.md](../../../backend/deploy/DEPLOY_GUIDE.md) 上传 `backend/` 并运行 `deploy/setup_ubuntu.sh`（自动限制 `journald` 日志至 `300M / 14day`，支持 `--port 37429` 直连高位端口，或 `--with-nginx --port 37429` 一键接入 Nginx 防扫描反代与 `fail2ban`）。
