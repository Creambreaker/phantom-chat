#!/usr/bin/env bash
set -euo pipefail

APP_DIR="/opt/phantom-chat"
PUBLIC_PORT=""
BACKEND_PORT="8000"
WITH_NGINX="0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --with-nginx)
      WITH_NGINX="1"
      shift
      ;;
    --port)
      PUBLIC_PORT="$2"
      shift 2
      ;;
    --backend-port)
      BACKEND_PORT="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [APP_DIR] [--port 37429] [--with-nginx] [--backend-port 8000]"
      exit 0
      ;;
    *)
      APP_DIR="$1"
      shift
      ;;
  esac
done

if [[ -z "${PUBLIC_PORT}" ]]; then
  if [[ "${WITH_NGINX}" == "1" ]]; then
    PUBLIC_PORT="37429"
  else
    PUBLIC_PORT="${BACKEND_PORT}"
  fi
fi

echo "==> Installing system dependencies (Python 3, venv, fail2ban)..."
sudo apt-get update -y
PKGS=(python3 python3-venv python3-pip fail2ban)
if [[ "${WITH_NGINX}" == "1" ]]; then
  PKGS+=(nginx)
fi
sudo apt-get install -y "${PKGS[@]}"
sudo systemctl enable --now fail2ban

echo "==> Creating virtualenv in ${APP_DIR}/.venv ..."
cd "${APP_DIR}"
python3 -m venv .venv
.venv/bin/pip install --upgrade pip
.venv/bin/pip install -r requirements.txt

ENV_FILE="${APP_DIR}/.env"
if [[ ! -f "${ENV_FILE}" ]]; then
  echo "==> Creating ${ENV_FILE} from deploy/.env.example ..."
  cp deploy/.env.example "${ENV_FILE}"
  chmod 600 "${ENV_FILE}"
  if [[ "${WITH_NGINX}" == "1" ]]; then
    sed -i "s|^PHANTOM_HOST=.*|PHANTOM_HOST=127.0.0.1|" "${ENV_FILE}"
    sed -i "s|^PHANTOM_PORT=.*|PHANTOM_PORT=${BACKEND_PORT}|" "${ENV_FILE}"
    sed -i "s|^PHANTOM_TRUST_PROXY_HEADERS=.*|PHANTOM_TRUST_PROXY_HEADERS=1|" "${ENV_FILE}"
  else
    sed -i "s|^PHANTOM_HOST=.*|PHANTOM_HOST=0.0.0.0|" "${ENV_FILE}"
    sed -i "s|^PHANTOM_PORT=.*|PHANTOM_PORT=${PUBLIC_PORT}|" "${ENV_FILE}"
    sed -i "s|^PHANTOM_TRUST_PROXY_HEADERS=.*|PHANTOM_TRUST_PROXY_HEADERS=0|" "${ENV_FILE}"
  fi
  sed -i "s|^PHANTOM_DATA_DIR=.*|PHANTOM_DATA_DIR=${APP_DIR}/data|" "${ENV_FILE}"
else
  echo "==> Keeping existing ${ENV_FILE} (not overwritten)."
fi

echo "==> Configuring systemd-journald log limits (300M / 14day)..."
sudo mkdir -p /etc/systemd/journald.conf.d
sudo tee /etc/systemd/journald.conf.d/phantom-chat.conf >/dev/null <<'EOF'
[Journal]
SystemMaxUse=300M
MaxRetentionSec=14day
EOF
sudo systemctl restart systemd-journald

echo "==> Installing systemd service..."
sudo cp deploy/phantom-chat.service /etc/systemd/system/phantom-chat.service
sudo sed -i "s|/opt/phantom-chat|${APP_DIR}|g" /etc/systemd/system/phantom-chat.service
sudo systemctl daemon-reload
sudo systemctl enable --now phantom-chat
sudo systemctl restart phantom-chat

if [[ "${WITH_NGINX}" == "1" ]]; then
  echo "==> Configuring Nginx reverse proxy on port ${PUBLIC_PORT} -> 127.0.0.1:${BACKEND_PORT} ..."
  NGINX_CONF="/etc/nginx/sites-available/phantom-chat"
  sudo cp deploy/nginx-phantom-chat.conf.template "${NGINX_CONF}"
  sudo sed -i "s|__PUBLIC_PORT__|${PUBLIC_PORT}|g" "${NGINX_CONF}"
  sudo sed -i "s|__BACKEND_PORT__|${BACKEND_PORT}|g" "${NGINX_CONF}"
  sudo ln -sf "${NGINX_CONF}" /etc/nginx/sites-enabled/phantom-chat
  sudo rm -f /etc/nginx/sites-enabled/default
  sudo nginx -t
  sudo systemctl enable --now nginx
  sudo systemctl reload nginx
fi

echo "==> Done! Service status:"
sudo systemctl status phantom-chat --no-pager
echo ""
echo "================ 安全上线检查清单 ================"
echo "1. 云防火墙/安全组：仅放行 TCP ${PUBLIC_PORT} 与 SSH 端口，关闭其余端口。"
if [[ "${WITH_NGINX}" == "1" ]]; then
  echo "2. Nginx 已启用：公网访问 http://<公网IP>:${PUBLIC_PORT}（后端仅监听 127.0.0.1:${BACKEND_PORT}）。"
else
  echo "2. 直连模式已启用：公网访问 http://<公网IP>:${PUBLIC_PORT}（如需接入 Nginx，按 DEPLOY_GUIDE.md 切换即可）。"
fi
echo "3. 请登录 Web 管理员后台（默认 0000 / 0000）立即修改管理员密码并设置非空入群邀请码！"
echo "4. 建议按 DEPLOY_GUIDE.md 开启 SSH 密钥登录并关闭密码登录（fail2ban 已自动启用）。"
echo "=================================================="
