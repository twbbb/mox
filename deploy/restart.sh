#!/usr/bin/env bash
# 重启 yw 上的 mox systemd 服务并探活。供工作台「重启」或手工调用。
set -euo pipefail

node="${1:-mox}"
HOST="${MOX_HOST:-yw}"

echo "::node ${node} start"

rc=0
for attempt in 1 2 3; do
    set +e
    ssh -o BatchMode=yes -o ConnectTimeout=10 "${HOST}" 'set -euo pipefail
        sudo systemctl restart mox
        for _ in $(seq 1 15); do
            if systemctl is-active --quiet mox && curl -fs -m 3 http://127.0.0.1:18080/ >/dev/null; then
                exit 0
            fi
            sleep 1
        done
        echo "mox 重启后本机探活失败" >&2
        sudo systemctl status mox --no-pager -n 20 >&2 || true
        exit 1
    '
    rc=$?
    set -e
    if [[ "${rc}" -eq 0 ]]; then
        break
    fi
    if [[ "${rc}" -ne 255 || "${attempt}" -eq 3 ]]; then
        exit "${rc}"
    fi
    echo "==> [mox] SSH 建连遇到抖动（第 ${attempt} 次），2 秒后重试..." >&2
    sleep 2
done

if ! curl -fsS -m 5 https://mx.westian.cn/ >/dev/null; then
    echo "mox 重启后公网探活 https://mx.westian.cn/ 失败" >&2
    exit 1
fi

echo "::node ${node} ok"
