# Phantom Chat v1.3 轻量云服务器部署与安全加固指南（Ubuntu 22.04 / 24.04，免备案）

本指南针对**国内轻量应用服务器 + 纯公网 IP（免备案）**场景设计，按低成本高性价比的防扫描、防爆破、防刷流量方案配置，同时**预留 Nginx 反向代理接口**（不影响 Windows 本地 `run_server.ps1` 直连测试）。

---

## 1. 服务器选购与基础防线（必做）
1. **财务兜底（固定流量包）**：选购 **2核2G 轻量应用服务器**（腾讯云/阿里云，每月自带 500GB~2TB 固定流量包，超额限速/停机，**切勿使用按量后付费带宽**，并在控制台开启流量与余额告警）。
2. **系统镜像**：Ubuntu 22.04 LTS 或 Ubuntu 24.04 LTS。
3. **SSH 密钥登录 + 关闭密码登录**（防 22 端口暴力破解）：
   - 在云控制台或本机生成 SSH 密钥对，把公钥写入服务器 `~/.ssh/authorized_keys` 并测试密钥登录成功；
   - 再编辑 `/etc/ssh/sshd_config`，设置 `PasswordAuthentication no`、`PubkeyAuthentication yes`，执行 `sudo systemctl restart ssh`。
4. **选择冷门高位端口 + 最小化防火墙**：
   - 避开 `80 / 443 / 8000 / 8080` 等高频扫描端口，改用一个冷门高位端口（例如 `37429`）；
   - 在云厂商控制台「防火墙 / 安全组」中，**仅放行 SSH 端口 + 你选定的业务高位端口（TCP）**，其余端口全部拒绝。

---

## 2. 上传后端代码到服务器
在本机 PowerShell 中执行（将 `<公网IP>` 替换为服务器 IP）：
```powershell
ssh root@<公网IP> "mkdir -p /opt/phantom-chat"
scp -r "D:\Phantom Chat\backend\app" "D:\Phantom Chat\backend\web" "D:\Phantom Chat\backend\deploy" "D:\Phantom Chat\backend\requirements.txt" root@<公网IP>:/opt/phantom-chat/
```

---

## 3. 一键安装与启动（两种模式可选）

登录服务器后进入 `/opt/phantom-chat` 并赋权脚本：
```bash
ssh root@<公网IP>
cd /opt/phantom-chat
chmod +x deploy/setup_ubuntu.sh
```

脚本会自动安装 Python 虚拟环境、启用 `fail2ban`（自动封禁 SSH 爆破 IP）、配置 `systemd-journald` 日志上限（`SystemMaxUse=300M`、`MaxRetentionSec=14day`）、生成 `/opt/phantom-chat/.env`（权限 `600`，默认生产关闭 `/docs` 与 `/openapi.json`）并注册 `systemd` 守护服务。

### 模式 A：无 Nginx 直连高位端口（最快上手）
```bash
./deploy/setup_ubuntu.sh /opt/phantom-chat --port 37429
```
- 后端直接监听 `0.0.0.0:37429`，且 `PHANTOM_TRUST_PROXY_HEADERS=0`（严格忽略客户端伪造的 `X-Forwarded-For` / `X-Real-IP`，堵死限流绕过）。

### 模式 B：启用 Nginx 反向代理（推荐，自带防扫描 `444` + 边缘限流）
```bash
./deploy/setup_ubuntu.sh /opt/phantom-chat --with-nginx --port 37429
```
- Nginx 监听公网高位端口 `37429`，对 `/.env`、`/.git`、`/wp-admin`、`/phpmyadmin`、`.php` 等常见漏洞扫描路径**直接返回 `444` 静默断连**，并对 `/api/auth/` 与 `/ws` 施加 IP 频控和并发连接限制。
- Python 后端仅监听 `127.0.0.1:8000`（不暴露公网），并开启 `PHANTOM_TRUST_PROXY_HEADERS=1`（仅信任 `127.0.0.1,::1` 转发的真实客户端 IP）。

### 后续从「模式 A」平滑切换为「模式 B（接入 Nginx）」
1. 编辑 `/opt/phantom-chat/.env`，修改为：
   ```dotenv
   PHANTOM_HOST=127.0.0.1
   PHANTOM_PORT=8000
   PHANTOM_TRUST_PROXY_HEADERS=1
   PHANTOM_TRUSTED_PROXY_IPS=127.0.0.1,::1
   ```
2. 重新运行 `./deploy/setup_ubuntu.sh /opt/phantom-chat --with-nginx --port 37429`（脚本不会覆盖你已有的 `.env`），并执行 `sudo systemctl restart phantom-chat` 即可。

---

## 4. 上线后必做安全动作
1. 浏览器访问 `http://<公网IP>:37429`，使用默认管理员账号 `0000` / 密码 `0000` 登录；
2. 立即在**设置 → 修改密码**中更换管理员强密码；
3. 打开右上角 **ADMIN 管理员后台**，设置一个**非空入群邀请码**（外人无邀请码无法注册，也无法查看任何聊天记录或在线成员）。

---

## 5. 客户端连接与日常运维
- **Android 客户端**：在登录页服务器地址栏填入 `<公网IP>:37429`。
- **iOS Safari / PC 浏览器**：直接访问 `http://<公网IP>:37429`。
- **查看后端实时日志**：`sudo journalctl -u phantom-chat -f`
- **重启后端 / Nginx**：`sudo systemctl restart phantom-chat` / `sudo systemctl reload nginx`
- **查看 fail2ban 封禁状态**：`sudo fail2ban-client status sshd`
- **数据备份**：聊天数据库与图片均在 `/opt/phantom-chat/data/`（`chat.db` + `uploads/`），定期打包该目录即可完整备份。

---

## 6. 40GB 服务器容量规划与自动存储治理

针对常见的 **40GB 系统盘轻量应用服务器**，服务端内置了自动存储治理引擎并配合系统日志硬限制，防止长期运行后图片或日志撑爆磁盘导致数据库写入失败。

### 6.1 40GB 磁盘空间预算参考

| 占用项 | 建议/默认上限 | 说明 |
| :--- | :--- | :--- |
| Ubuntu 系统 + APT + Python `.venv` + Nginx | ~4 ~ 6 GB | 建议定期执行 `sudo apt-get clean` 清理安装包缓存 |
| `systemd-journald` 系统日志 | **300 MB / 14 天** | `setup_ubuntu.sh` 自动写入 `/etc/systemd/journald.conf.d/phantom-chat.conf` 并重启生效 |
| 聊天图片与头像（`data/uploads/`） | **10 GB（10240 MB）** | 默认 90 天优雅过期；超出配额按最旧图片 FIFO 清理至 90% 低水位（约 9 GB） |
| SQLite 数据库与 WAL（`chat.db*`） | 数十 ~ 数百 MB | 默认保留 180 天文本与记录，自动执行 `WAL TRUNCATE` 与 `VACUUM` 回收空闲页 |
| 磁盘保护冗余空间 | **4 GB 触发应急 / 1 GB 硬停** | 低于 4 GB 触发应急清理；低于 1 GB 拒绝新图片上传（HTTP `507`），**纯文字聊天不受影响** |

### 6.2 默认存储策略与 `.env` 参数

以下参数可在 `deploy/.env.example`（或 `/opt/phantom-chat/.env`）中预设；首次启动会作为初始种子写入数据库 `app_settings`：

| 环境变量 | 默认值 | 含义 |
| :--- | :--- | :--- |
| `PHANTOM_STORAGE_AUTO_CLEANUP` | `1` | 启用后台自动清理任务（`1` 开启，`0` 关闭） |
| `PHANTOM_STORAGE_CLEANUP_INTERVAL_MINUTES` | `60` | 巡检间隔（分钟，范围 `5 ~ 10080`） |
| `PHANTOM_STORAGE_IMAGE_MAX_AGE_DAYS` | `90` | **图片自动过期天数**：删除磁盘原图与缩略图，保留消息时间线、引用关系与配文，客户端显示「图片已过期自动清理」（设为 `0` 关闭按天过期） |
| `PHANTOM_STORAGE_MAX_UPLOADS_MB` | `10240` | **`uploads/` 目录配额（10 GB）**：超额后按创建时间从旧到新清理图片至配额的 90% 水位（设为 `0` 不限） |
| `PHANTOM_STORAGE_MIN_FREE_DISK_MB` | `4096` | **磁盘剩余空间应急阈值（4 GB）**：低于此值时立即触发紧急 FIFO 清理（设为 `0` 关闭） |
| `PHANTOM_STORAGE_HARD_STOP_FREE_DISK_MB` | `1024` | **磁盘硬停阈值（1 GB）**：上传图片前检查可用空间，低于此值返回 HTTP `507`，保护系统盘与 SQLite 不断写；文字消息仍可正常发送 |
| `PHANTOM_STORAGE_MESSAGE_MAX_AGE_DAYS` | `180` | **文本与历史消息保留天数（默认 180 天）**：超出 180 天的旧消息及其关联媒体将被清理；如需永久保留文本记录，可改为 `0` |

> 其他自动治理能力：每次清理会自动回收 `uploads/images/` 与 `uploads/avatars/` 中未被引用的**孤儿文件**（跳过最近 10 分钟内修改的文件以防误删在途上传），并在批量删除或手动压缩时执行 `PRAGMA wal_checkpoint(TRUNCATE)` / `VACUUM`。

### 6.3 Web 管理员后台在线管理（「存储与自动清理」）

1. 使用管理员账号（如 `0000`）登录 Web 端，打开右上角 **ADMIN 管理员后台**，切换到 **「存储与自动清理」** 标签页；
2. 面板实时展示服务器磁盘总空间/已用/剩余进度条、`uploads/` 配额占用及 `chat.db` / `WAL` / 头像 / 聊天图片明细；
3. 可直接修改并点击 **「保存存储策略」**（即时热生效并持久化到 SQLite，重启后仍以数据库配置为准）；
4. 也可按需点击 **「立即按策略清理 + 孤儿文件回收」** 或 **「压缩数据库（WAL + VACUUM）」** 手动释放空间并查看最近一次清理报告。

### 6.4 `systemd-journald` 日志上限说明与巡检

`deploy/setup_ubuntu.sh` 会自动创建 `/etc/systemd/journald.conf.d/phantom-chat.conf`：
```ini
[Journal]
SystemMaxUse=300M
MaxRetentionSec=14day
```
并执行 `sudo systemctl restart systemd-journald`。日常可通过以下命令确认系统磁盘与日志占用：
```bash
df -h
sudo journalctl --disk-usage
```
