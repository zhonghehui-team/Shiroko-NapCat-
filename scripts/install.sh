#!/usr/bin/env bash
set -euo pipefail

# Shiroko-NapCat Linux 一键部署脚本
# 用法:
#   curl -fsSL <url> | bash
#   bash scripts/install.sh [--mode shell|framework] [--version latest|vX.Y.Z] [--install-dir DIR] [--qq-dir DIR] [--no-service]

REPO="zhonghehui-team/Shiroko-NapCat-"
MODE="shell"
VERSION="latest"
INSTALL_DIR=""
QQ_DIR=""
CREATE_SERVICE="1"
SERVICE_NAME="shiroko-napcat"
FORCE="0"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

log() { echo -e "${CYAN}[Shiroko-NapCat]${NC} $*"; }
ok()  { echo -e "${GREEN}[OK]${NC} $*"; }
warn(){ echo -e "${YELLOW}[WARN]${NC} $*"; }
err() { echo -e "${RED}[ERR]${NC} $*" >&2; }
die() { err "$*"; exit 1; }

usage() {
  cat <<'EOF'
Shiroko-NapCat Linux 部署脚本

选项:
  --mode shell|framework     安装模式（默认: shell）
  --version latest|<tag>     版本标签，默认 latest
  --install-dir <dir>        安装目录（默认: /opt/shiroko-napcat）
  --qq-dir <dir>             QQ 安装目录（默认自动探测 /opt/QQ）
  --service-name <name>      systemd 服务名（默认: shiroko-napcat）
  --no-service               不创建 systemd 服务
  --force                    覆盖已存在的安装目录
  -h, --help                 显示帮助

示例:
  sudo bash scripts/install.sh
  sudo bash scripts/install.sh --mode framework --version v4.18.42-shiroko.1
  sudo bash scripts/install.sh --install-dir /srv/shiroko-napcat --no-service
EOF
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1
}

as_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    if need_cmd sudo; then
      sudo "$@"
    else
      die "需要 root 权限: $*"
    fi
  else
    "$@"
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) MODE="${2:-}"; shift 2 ;;
    --version) VERSION="${2:-}"; shift 2 ;;
    --install-dir) INSTALL_DIR="${2:-}"; shift 2 ;;
    --qq-dir) QQ_DIR="${2:-}"; shift 2 ;;
    --service-name) SERVICE_NAME="${2:-}"; shift 2 ;;
    --no-service) CREATE_SERVICE="0"; shift 1 ;;
    --force) FORCE="1"; shift 1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数: $1（使用 --help 查看）" ;;
  esac
done

case "$MODE" in
  shell|framework) ;;
  *) die "--mode 仅支持 shell 或 framework" ;;
esac

ARCH="$(uname -m)"
case "$ARCH" in
  x86_64|amd64) ARCH_LABEL="x64" ;;
  aarch64|arm64) ARCH_LABEL="arm64" ;;
  *) warn "未识别架构: $ARCH，将按原样继续" ; ARCH_LABEL="$ARCH" ;;
esac

if [[ -z "$INSTALL_DIR" ]]; then
  INSTALL_DIR="/opt/shiroko-napcat"
fi

if [[ -z "$QQ_DIR" ]]; then
  if [[ -d "/opt/QQ" ]]; then
    QQ_DIR="/opt/QQ"
  elif [[ -d "/usr/share/QQ" ]]; then
    QQ_DIR="/usr/share/QQ"
  else
    QQ_DIR="/opt/QQ"
  fi
fi

for c in curl unzip; do
  need_cmd "$c" || die "缺少依赖命令: $c"
done

TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

api_base="https://api.github.com/repos/${REPO}/releases"
release_json="${TMP_DIR}/release.json"

log "检测环境: os=$(uname -s) arch=${ARCH_LABEL} mode=${MODE}"
log "安装目录: ${INSTALL_DIR}"
log "QQ 目录: ${QQ_DIR}"

if [[ "$VERSION" == "latest" ]]; then
  log "获取最新发布信息..."
  http_code="$(curl -sSL -w '%{http_code}' -o "$release_json" "${api_base}/latest")" || true
  if [[ "$http_code" != "200" ]]; then
    # /releases/latest 不包含 prerelease，回退到 releases 列表
    releases_json="${TMP_DIR}/releases.json"
    http_code="$(curl -sSL -w '%{http_code}' -o "$releases_json" "${api_base}?per_page=20")" || true
    if [[ "$http_code" != "200" ]]; then
      err "获取 release 列表失败 (HTTP ${http_code})"
      err "你也可以手动指定版本：--version v5.0.0-shiroko.1"
      exit 1
    fi
    if need_cmd python3; then
      python3 - "$releases_json" "$release_json" <<'PY'
import json,sys
releases = json.load(open(sys.argv[1]))
pick = None
for r in releases:
    if r.get('draft'):
        continue
    if r.get('assets'):
        pick = r
        break
    if pick is None:
        pick = r
if not pick:
    sys.exit(2)
open(sys.argv[2], 'w').write(json.dumps(pick))
PY
    else
      # 无 python3 时的简单兜底：取第一个 tag_name
      TAG_NAME="$(grep -o '"tag_name"[[:space:]]*:[[:space:]]*"[^"]*"' "$releases_json" | head -1 | sed 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/')"
      [[ -n "$TAG_NAME" ]] || die "无法从 release 列表解析版本"
      http_code="$(curl -sSL -w '%{http_code}' -o "$release_json" "${api_base}/tags/${TAG_NAME}")" || true
      [[ "$http_code" == "200" ]] || die "获取 release 失败 (HTTP ${http_code})"
    fi
  fi
else
  release_url="${api_base}/tags/${VERSION}"
  log "获取发布信息: ${release_url}"
  http_code="$(curl -sSL -w '%{http_code}' -o "$release_json" "$release_url")" || true
  if [[ "$http_code" != "200" ]]; then
    err "获取 release 失败 (HTTP ${http_code})"
    err "你也可以手动指定版本：--version v5.0.0-shiroko.1"
    exit 1
  fi
fi

if need_cmd python3; then
  TAG_NAME="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("tag_name",""))' "$release_json")"
else
  TAG_NAME="$(grep -o '"tag_name"[[:space:]]*:[[:space:]]*"[^"]*"' "$release_json" | head -1 | sed 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/')"
fi
[[ -n "$TAG_NAME" ]] || die "无法解析 release tag_name"
ok "目标版本: ${TAG_NAME}"

if [[ "$MODE" == "shell" ]]; then
  ASSET_NAME="NapCat.Shell.zip"
else
  ASSET_NAME="NapCat.Framework.zip"
fi

# 优先使用 release 中的 browser_download_url
DOWNLOAD_URL=""
if need_cmd python3; then
  DOWNLOAD_URL="$(python3 - "$release_json" "$ASSET_NAME" <<'PY'
import json,sys
data=json.load(open(sys.argv[1]))
name=sys.argv[2]
for a in data.get('assets',[]):
    if a.get('name') == name:
        print(a.get('browser_download_url',''))
        break
PY
)"
fi
if [[ -z "$DOWNLOAD_URL" ]]; then
  DOWNLOAD_URL="https://github.com/${REPO}/releases/download/${TAG_NAME}/${ASSET_NAME}"
fi

ZIP_PATH="${TMP_DIR}/${ASSET_NAME}"

log "下载: ${DOWNLOAD_URL}"
http_code="$(curl -fL --retry 3 --retry-delay 2 -w '%{http_code}' -o "$ZIP_PATH" "$DOWNLOAD_URL")" || true
if [[ "$http_code" != "200" ]]; then
  err "下载失败 (HTTP ${http_code}): ${DOWNLOAD_URL}"
  err "请确认该 Release 已包含 ${ASSET_NAME}，或手动指定可用版本：--version v4.18.42-shiroko.1"
  exit 1
fi
ok "下载完成: ${ASSET_NAME}"

if [[ -d "$INSTALL_DIR" && "$FORCE" != "1" ]]; then
  warn "安装目录已存在: ${INSTALL_DIR}"
  warn "将执行覆盖更新（保留 config/ 与 logs/）; 如需全量重装请加 --force"
fi

WORK_DIR="${TMP_DIR}/extract"
mkdir -p "$WORK_DIR"
unzip -oq "$ZIP_PATH" -d "$WORK_DIR"

# 兼容 zip 根目录结构
SRC_DIR="$WORK_DIR"
if [[ ! -f "$SRC_DIR/package.json" && ! -f "$SRC_DIR/napcat.mjs" ]]; then
  found="$(find "$WORK_DIR" -maxdepth 2 -type f \( -name 'napcat.mjs' -o -name 'package.json' \) | head -1 || true)"
  if [[ -n "$found" ]]; then
    SRC_DIR="$(dirname "$found")"
  fi
fi

as_root mkdir -p "$INSTALL_DIR"

# 备份 config/logs
BACKUP_DIR="${TMP_DIR}/backup"
mkdir -p "$BACKUP_DIR"
for keep in config logs; do
  if [[ -d "${INSTALL_DIR}/${keep}" ]]; then
    cp -a "${INSTALL_DIR}/${keep}" "${BACKUP_DIR}/${keep}"
  fi
done

if [[ "$FORCE" == "1" && -d "$INSTALL_DIR" ]]; then
  log "清理旧安装 (--force)"
  as_root find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
fi

log "部署文件到 ${INSTALL_DIR}"
as_root cp -a "${SRC_DIR}/." "${INSTALL_DIR}/"

# 恢复 config/logs
for keep in config logs; do
  if [[ -d "${BACKUP_DIR}/${keep}" ]]; then
    as_root mkdir -p "${INSTALL_DIR}/${keep}"
    as_root cp -a "${BACKUP_DIR}/${keep}/." "${INSTALL_DIR}/${keep}/"
  fi
done

# 基础配置
as_root mkdir -p "${INSTALL_DIR}/config"
if [[ ! -f "${INSTALL_DIR}/config/napcat.json" ]]; then
  cat > "${TMP_DIR}/napcat.json" <<'JSON'
{
  "fileLog": true,
  "consoleLog": true,
  "fileLogLevel": "debug",
  "consoleLogLevel": "info",
  "packetBackend": "auto",
  "packetServer": "",
  "o3HookMode": 0,
  "autoTimeSync": true,
  "sendMessageDelayMs": 0,
  "sendMessageRandomDelayMs": 0,
  "bypass": {
    "hook": true,
    "window": true,
    "module": true,
    "process": true,
    "container": true,
    "js": true
  }
}
JSON
  as_root cp "${TMP_DIR}/napcat.json" "${INSTALL_DIR}/config/napcat.json"
  ok "已生成默认配置: ${INSTALL_DIR}/config/napcat.json"
else
  ok "保留现有配置: ${INSTALL_DIR}/config/napcat.json"
fi

# 启动脚本
cat > "${TMP_DIR}/run.sh" <<RUN
#!/usr/bin/env bash
set -euo pipefail
export NAPCAT_QQ_PATH="\${NAPCAT_QQ_PATH:-${QQ_DIR}}"
cd "${INSTALL_DIR}"
exec node napcat.mjs "\$@"
RUN
as_root cp "${TMP_DIR}/run.sh" "${INSTALL_DIR}/run.sh"
as_root chmod +x "${INSTALL_DIR}/run.sh"

# systemd 服务
if [[ "$CREATE_SERVICE" == "1" ]]; then
  if need_cmd systemctl; then
    SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
    cat > "${TMP_DIR}/${SERVICE_NAME}.service" <<SERVICE
[Unit]
Description=Shiroko-NapCat (${MODE})
After=network.target

[Service]
Type=simple
WorkingDirectory=${INSTALL_DIR}
Environment=NAPCAT_QQ_PATH=${QQ_DIR}
ExecStart=/usr/bin/env node ${INSTALL_DIR}/napcat.mjs
Restart=on-failure
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
SERVICE
    as_root cp "${TMP_DIR}/${SERVICE_NAME}.service" "$SERVICE_FILE"
    as_root systemctl daemon-reload
    ok "已创建 systemd 服务: ${SERVICE_NAME}"
    log "启动:   sudo systemctl start ${SERVICE_NAME}"
    log "开机启动: sudo systemctl enable ${SERVICE_NAME}"
    log "查看日志: sudo journalctl -u ${SERVICE_NAME} -f"
  else
    warn "未检测到 systemd，跳过服务创建"
  fi
else
  log "已跳过 systemd 服务创建（--no-service）"
fi

echo
ok "Shiroko-NapCat ${TAG_NAME} (${MODE}) 部署完成"
echo -e "  安装目录: ${INSTALL_DIR}"
echo -e "  QQ 目录:  ${QQ_DIR}"
echo -e "  启动命令: ${INSTALL_DIR}/run.sh"
echo -e "  配置文件: ${INSTALL_DIR}/config/napcat.json"
if [[ ! -x "${QQ_DIR}/qq" && ! -d "${QQ_DIR}/resources" ]]; then
  warn "未检测到 QQ 安装（${QQ_DIR}）。请先安装 Linux QQ，再启动 Shiroko-NapCat。"
fi
