#!/usr/bin/env bash
set -euo pipefail

# 本机交叉编译 Mox Linux amd64 可执行文件，并校验 deploy/*.conf.example 配置模板语法与语义
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOX_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DIST_DIR="${SCRIPT_DIR}/dist"
OUT_BIN="${DIST_DIR}/mox-linux-amd64"

mkdir -p "${DIST_DIR}"

# 选择满足 go.mod 版本要求（>= 1.26）的 Go 工具链
GO_BIN="${GO_BIN:-go}"
if ! "${GO_BIN}" version | grep -qE 'go1\.(2[6-9]|[3-9][0-9])'; then
    if [[ -x "/usr/local/bin/go" ]] && env -u GOROOT /usr/local/bin/go version | grep -qE 'go1\.(2[6-9]|[3-9][0-9])'; then
        unset GOROOT
        GO_BIN="/usr/local/bin/go"
    fi
fi
echo "==> 使用 Go 工具链: $("${GO_BIN}" version)"

echo "==> 交叉编译 Mox (linux/amd64)..."
(
    cd "${MOX_ROOT}"
    GOOS=linux GOARCH=amd64 CGO_ENABLED=0 "${GO_BIN}" build -trimpath -o "${OUT_BIN}" .
)

echo "==> 校验构建产物架构..."
file "${OUT_BIN}"
if ! file "${OUT_BIN}" | grep -q "ELF 64-bit.*x86-64"; then
    echo "构建产物不是预期的 ELF 64-bit x86-64 可执行文件" >&2
    exit 1
fi

echo "==> 使用本机 mox 校验 deploy/mox.conf.example 与 deploy/domains.conf.example..."
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

mkdir -p "${TMP_DIR}/config/tls" "${TMP_DIR}/data"

# 本机可能不存在 ubuntu 用户，校验时替换为当前用户；同时用 RFC 5737 示例 IP 替换公网 IP 占位符，以完整走通 PrepareStaticConfig 与 ParseDynamicConfig
CURRENT_USER="$(id -un)"
sed -e "s/^User: ubuntu$/User: ${CURRENT_USER}/" \
    -e "s/__YW_PUBLIC_IP__/203.0.113.10/g" \
    "${SCRIPT_DIR}/mox.conf.example" > "${TMP_DIR}/config/mox.conf"
cp "${SCRIPT_DIR}/domains.conf.example" "${TMP_DIR}/config/domains.conf"
touch "${TMP_DIR}/config/adminpasswd"

# 生成临时自签证书用于校验 TLS.KeyCerts 加载链路
openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "${TMP_DIR}/config/tls/privkey.pem" \
    -out "${TMP_DIR}/config/tls/fullchain.pem" \
    -days 1 -subj "/CN=mx.westian.cn" >/dev/null 2>&1

(
    cd "${MOX_ROOT}"
    "${GO_BIN}" run . -config "${TMP_DIR}/config/mox.conf" config test
    "${GO_BIN}" run . version
)

echo "==> 构建与配置模板校验全部通过: ${OUT_BIN}"
