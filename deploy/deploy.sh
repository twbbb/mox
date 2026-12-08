#!/usr/bin/env bash
# 幂等编译并发布 Mox 邮件服务到 yw：
#   1. 本机交叉编译 linux/amd64 二进制并校验配置模板
#   2. 原子替换远端 /home/ubuntu/mox/mox（绝不触碰 config/ 与 data/）
#   3. 同步 systemd / nginx / certbot-hook 公共模板并重载重启
#   4. 探活本机 Webmail（/mail/）与运维台 400 门禁
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOST="${MOX_HOST:-yw}"
REMOTE_DIR="/home/ubuntu/mox"
BIN_PATH="${SCRIPT_DIR}/dist/mox-linux-amd64"
YUNWEI_IP="${YUNWEI_IP:-$(ssh -G "${HOST}" 2>/dev/null | awk '/^hostname /{print $2; exit}' || true)}"
if [[ ! "${YUNWEI_IP}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
    echo "无法从 SSH 配置解析 ${HOST} 的有效公网 IP（当前值: '${YUNWEI_IP}'），请检查 ~/.ssh/config 或通过 YUNWEI_IP 环境变量指定" >&2
    exit 1
fi

CTL_DIR="$(mktemp -d)"
CTL_SOCK="${CTL_DIR}/ssh.sock"
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10 -o ControlMaster=auto -o "ControlPath=${CTL_SOCK}" -o ControlPersist=60)
cleanup() {
    ssh -o "ControlPath=${CTL_SOCK}" -O exit "${HOST}" >/dev/null 2>&1 || true
    rm -rf "${CTL_DIR}"
}
trap cleanup EXIT

ensure_ssh() {
    local attempt rc
    for attempt in 1 2 3; do
        set +e
        ssh "${SSH_OPTS[@]}" "${HOST}" true
        rc=$?
        set -e
        if [[ "${rc}" -eq 0 ]]; then
            return 0
        fi
        if [[ "${rc}" -ne 255 || "${attempt}" -eq 3 ]]; then
            return "${rc}"
        fi
        echo "==> [mox] SSH 建连遇到抖动（第 ${attempt} 次），2 秒后重试..." >&2
        sleep 2
    done
}

sync_root_file() {
    local src="$1"
    local dst="$2"
    rsync -az -e "ssh ${SSH_OPTS[*]}" --rsync-path="sudo rsync" "${src}" "${HOST}:${dst}"
}

echo "::node mox start"

echo "==> [mox] 编译最新 linux/amd64 二进制并校验模板"
"${SCRIPT_DIR}/build.sh"

if [[ ! -f "${BIN_PATH}" ]]; then
    echo "缺少构建产物: ${BIN_PATH}" >&2
    exit 1
fi

echo "==> [mox] 同步二进制到 ${HOST}:${REMOTE_DIR}/mox.new 并原子替换"
ensure_ssh
ssh "${SSH_OPTS[@]}" "${HOST}" "mkdir -p '${REMOTE_DIR}'"
rsync -az -e "ssh ${SSH_OPTS[*]}" "${BIN_PATH}" "${HOST}:${REMOTE_DIR}/mox.new"
ssh "${SSH_OPTS[@]}" "${HOST}" "chmod 755 '${REMOTE_DIR}/mox.new' && mv -f '${REMOTE_DIR}/mox.new' '${REMOTE_DIR}/mox'"

echo "==> [mox] 同步公共系统模板（不触碰 config/、data/ 与 yunwei.conf）"
sync_root_file "${SCRIPT_DIR}/mox.service" "/etc/systemd/system/mox.service"
sync_root_file "${SCRIPT_DIR}/nginx-mx.westian.cn.conf" "/etc/nginx/sites-available/mx.westian.cn.conf"
sync_root_file "${SCRIPT_DIR}/certbot-mox-hook.sh" "/etc/letsencrypt/renewal-hooks/deploy/mox-reload.sh"

echo "==> [mox] 重载 nginx 并重启 mox 服务"
ssh "${SSH_OPTS[@]}" "${HOST}" 'set -euo pipefail
    sudo chown root:root /etc/systemd/system/mox.service \
        /etc/nginx/sites-available/mx.westian.cn.conf \
        /etc/letsencrypt/renewal-hooks/deploy/mox-reload.sh
    sudo chmod 644 /etc/systemd/system/mox.service /etc/nginx/sites-available/mx.westian.cn.conf
    sudo chmod 755 /etc/letsencrypt/renewal-hooks/deploy/mox-reload.sh
    sudo ln -sf /etc/nginx/sites-available/mx.westian.cn.conf /etc/nginx/sites-enabled/mx.westian.cn.conf
    sudo nginx -t
    sudo systemctl reload nginx
    sudo systemctl daemon-reload
    sudo systemctl enable mox >/dev/null
    sudo systemctl restart mox
'

echo "==> [mox] 轮询探活与回归校验"
ready=0
for _ in $(seq 1 15); do
    if ssh "${SSH_OPTS[@]}" "${HOST}" "systemctl is-active --quiet mox && curl -fs -m 3 -H 'Host: mx.westian.cn' http://127.0.0.1:18080/mail/ >/dev/null"; then
        ready=1
        break
    fi
    sleep 1
done

if [[ "${ready}" -ne 1 ]]; then
    echo "mox 探活失败（systemctl is-active 或本机 http://127.0.0.1:18080/mail/ 未就绪）" >&2
    ssh "${SSH_OPTS[@]}" "${HOST}" "sudo systemctl status mox --no-pager -n 20" >&2 || true
    exit 1
fi

yunwei_code="$(curl -sk -m 5 -o /dev/null -w "%{http_code}" "https://${YUNWEI_IP}/")"
if [[ "${yunwei_code}" != "400" ]]; then
    echo "运维台 mTLS 门禁校验异常：期望 400，实际 ${yunwei_code}" >&2
    exit 1
fi
echo "==> [mox] 探活通过（本机 /mail/ 正常，运维台门禁 ${yunwei_code} 正常）"

echo "::node mox ok"
