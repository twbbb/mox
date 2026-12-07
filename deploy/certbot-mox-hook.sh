#!/usr/bin/env bash
set -euo pipefail

# Certbot deploy-hook：将 mx.westian.cn 的最新证书同步至 Mox TLS 目录，并重载 nginx 与重启 mox
DOMAIN="mx.westian.cn"
SRC_DIR="/etc/letsencrypt/live/${DOMAIN}"
DST_DIR="/home/ubuntu/mox/config/tls"

if [[ ! -f "${SRC_DIR}/fullchain.pem" || ! -f "${SRC_DIR}/privkey.pem" ]]; then
    echo "证书文件不存在: ${SRC_DIR}" >&2
    exit 1
fi

install -d -m 700 -o ubuntu -g ubuntu "${DST_DIR}"
install -m 600 -o ubuntu -g ubuntu "${SRC_DIR}/fullchain.pem" "${DST_DIR}/fullchain.pem"
install -m 600 -o ubuntu -g ubuntu "${SRC_DIR}/privkey.pem" "${DST_DIR}/privkey.pem"

# 重载 nginx
if systemctl is-active --quiet nginx; then
    nginx -t
    systemctl reload nginx
fi

# 重启 mox 使新证书生效
if systemctl is-active --quiet mox; then
    systemctl restart mox
fi

echo "证书已同步至 ${DST_DIR} 并完成服务重载/重启"
