#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Oreyzon full automated installer

Usage:
  sudo bash scripts/install_oreyzon.sh \
    --admin-pass 'StrongPass123!' \
    --ns-subdomain t.example.com

Options:
  --admin-user <name>         Admin username (default: admin)
  --admin-pass <password>     Admin password (required if OREYZON_ADMIN_PASS is empty)
  --repo-url <url>            Clone source from git URL (for direct GitHub install)
  --repo-ref <ref>            Git branch/tag (default: main)
  --panel-port <port>         Panel port (default: 9090)
  --panel-host <host>         Panel bind host (default: 0.0.0.0)
  --install-dir <path>        Install path (default: /opt/oreyzon)
  --repo-dir <path>           Source repo path (default: parent of this script)
  --auth-v2 <true|false>      Enable auth v2 (default: true)
  --skip-copy                 Do not sync source to install-dir

  --skip-dnstt-install        Install panel only (skip dnstt configure/install)
  --ns-subdomain <domain>     Required for dnstt install mode (NS subdomain)
  --network-profile <name>    stable|balanced|lossy|iran-optimized (default: balanced)
  --tunnel-mode <mode>        socks|ssh|vless (default: socks)
  --vless-port <port>         VLESS inbound port when mode=vless (default: 21080)
  --vless-uuid <uuid>         VLESS UUID (optional, auto-generated if empty)
  --mtu <value>               512..1232 (optional)
  --adaptive-mtu <true|false> (default: true)
  --interactive               Force interactive prompts
  --non-interactive           Disable interactive prompts

  -h, --help                  Show help
USAGE
}

log_info() { echo "[INFO] $*"; }
log_warn() { echo "[WARN] $*"; }
log_err() { echo "[ERROR] $*" >&2; }

die() {
  log_err "$*"
  exit 1
}

require_root() {
  [[ ${EUID:-0} -eq 0 ]] || die "run as root"
}

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

to_abs() {
  local path="$1"
  if [[ -d "$path" ]]; then
    (cd "$path" && pwd -P)
  else
    local parent
    parent=$(cd "$(dirname "$path")" && pwd -P)
    printf '%s/%s\n' "$parent" "$(basename "$path")"
  fi
}

validate_bool() {
  [[ "$1" == "true" || "$1" == "false" ]]
}

validate_domain() {
  local domain="$1"
  [[ ${#domain} -le 253 ]] || return 1
  [[ "$domain" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$ ]]
}

validate_profile() {
  case "$1" in
    stable|balanced|lossy|iran-optimized) return 0 ;;
    *) return 1 ;;
  esac
}

validate_mode() {
  case "$1" in
    socks|ssh|vless) return 0 ;;
    *) return 1 ;;
  esac
}

validate_uuid() {
  [[ "$1" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$ ]]
}

validate_mtu() {
  local mtu="$1"
  [[ "$mtu" =~ ^[0-9]+$ ]] || return 1
  (( mtu >= 512 && mtu <= 1232 ))
}

prompt_with_default() {
  local var_name="$1"
  local prompt="$2"
  local current="$3"
  local value=""
  read -r -p "${prompt} [${current}]: " value
  if [[ -n "$value" ]]; then
    printf -v "$var_name" '%s' "$value"
  else
    printf -v "$var_name" '%s' "$current"
  fi
}

prompt_yes_no() {
  local var_name="$1"
  local prompt="$2"
  local current="$3"
  local value=""
  while true; do
    if [[ "$current" == "true" ]]; then
      read -r -p "${prompt} [Y/n]: " value
    else
      read -r -p "${prompt} [y/N]: " value
    fi
    case "${value,,}" in
      "")
        printf -v "$var_name" '%s' "$current"
        return 0
        ;;
      y|yes|1|true|on)
        printf -v "$var_name" 'true'
        return 0
        ;;
      n|no|0|false|off)
        printf -v "$var_name" 'false'
        return 0
        ;;
      *)
        log_warn "Please answer yes or no"
        ;;
    esac
  done
}

prompt_password() {
  local value=""
  while true; do
    if [[ -n "$ADMIN_PASS" ]]; then
      read -r -s -p "Admin password [Enter=keep current]: " value
      echo ""
      if [[ -z "$value" ]]; then
        return 0
      fi
      ADMIN_PASS="$value"
      return 0
    fi
    read -r -s -p "Admin password: " value
    echo ""
    if [[ -n "$value" ]]; then
      ADMIN_PASS="$value"
      return 0
    fi
    log_warn "Password cannot be empty"
  done
}

prompt_network_profile() {
  local value=""
  while true; do
    read -r -p "Network profile [stable|balanced|lossy|iran-optimized] (${NETWORK_PROFILE}): " value
    if [[ -z "$value" ]]; then
      return 0
    fi
    case "${value,,}" in
      1|stable) NETWORK_PROFILE="stable"; return 0 ;;
      2|balanced) NETWORK_PROFILE="balanced"; return 0 ;;
      3|lossy) NETWORK_PROFILE="lossy"; return 0 ;;
      4|iran-optimized) NETWORK_PROFILE="iran-optimized"; return 0 ;;
      *) log_warn "Invalid profile";;
    esac
  done
}

prompt_tunnel_mode() {
  local value=""
  while true; do
    read -r -p "Tunnel mode [socks|ssh|vless] (${TUNNEL_MODE}): " value
    if [[ -z "$value" ]]; then
      return 0
    fi
    case "${value,,}" in
      1|socks) TUNNEL_MODE="socks"; return 0 ;;
      2|ssh) TUNNEL_MODE="ssh"; return 0 ;;
      3|vless) TUNNEL_MODE="vless"; return 0 ;;
      *) log_warn "Invalid tunnel mode";;
    esac
  done
}

prompt_vless_port() {
  local value=""
  while true; do
    read -r -p "VLESS inbound port [1..65535] (${VLESS_PORT}): " value
    if [[ -z "$value" ]]; then
      return 0
    fi
    if [[ "$value" =~ ^[0-9]+$ ]] && (( value >= 1 && value <= 65535 )); then
      VLESS_PORT="$value"
      return 0
    fi
    log_warn "Port must be 1..65535"
  done
}

prompt_vless_uuid() {
  local value=""
  while true; do
    read -r -p "VLESS UUID (Enter=auto/current): " value
    if [[ -z "$value" ]]; then
      return 0
    fi
    if validate_uuid "$value"; then
      VLESS_UUID="$value"
      return 0
    fi
    log_warn "Invalid UUID format"
  done
}

prompt_mtu() {
  local value=""
  while true; do
    if [[ -n "$MTU" ]]; then
      read -r -p "MTU [512..1232] (${MTU}, Enter=keep, auto=empty): " value
    else
      read -r -p "MTU [512..1232] (Enter=auto): " value
    fi
    if [[ -z "$value" ]]; then
      return 0
    fi
    if [[ "${value,,}" == "auto" ]]; then
      MTU=""
      return 0
    fi
    if validate_mtu "$value"; then
      MTU="$value"
      return 0
    fi
    log_warn "MTU must be 512..1232"
  done
}

interactive_wizard() {
  log_info "Interactive setup (press Enter to keep defaults)"
  prompt_with_default ADMIN_USER "Admin username" "$ADMIN_USER"
  prompt_password
  prompt_with_default PANEL_HOST "Panel host" "$PANEL_HOST"

  local port_input=""
  while true; do
    read -r -p "Panel port [${PANEL_PORT}]: " port_input
    if [[ -z "$port_input" ]]; then
      break
    fi
    if [[ "$port_input" =~ ^[0-9]+$ ]] && (( port_input >= 1 && port_input <= 65535 )); then
      PANEL_PORT="$port_input"
      break
    fi
    log_warn "Port must be 1..65535"
  done

  prompt_yes_no AUTH_V2 "Enable Auth V2 session login?" "$AUTH_V2"
  prompt_yes_no DNSTT_INSTALL "Install and configure dnstt now?" "$DNSTT_INSTALL"

  if [[ "$DNSTT_INSTALL" == "true" ]]; then
    local domain_input=""
    while true; do
      if [[ -n "$NS_SUBDOMAIN" ]]; then
        read -r -p "NS subdomain [${NS_SUBDOMAIN}]: " domain_input
      else
        read -r -p "NS subdomain (required, e.g., t.example.com): " domain_input
      fi
      if [[ -z "$domain_input" ]]; then
        if [[ -n "$NS_SUBDOMAIN" ]]; then
          break
        fi
        log_warn "NS subdomain is required"
        continue
      fi
      if validate_domain "$domain_input"; then
        NS_SUBDOMAIN="$domain_input"
        break
      fi
      log_warn "Invalid domain format"
    done
    prompt_network_profile
    prompt_tunnel_mode
    if [[ "$TUNNEL_MODE" == "vless" ]]; then
      prompt_vless_port
      prompt_vless_uuid
    fi
    prompt_yes_no ADAPTIVE_MTU "Enable adaptive MTU?" "$ADAPTIVE_MTU"
    prompt_mtu
  fi
}

ADMIN_USER="admin"
ADMIN_PASS="${OREYZON_ADMIN_PASS:-}"
PANEL_PORT="9090"
PANEL_HOST="0.0.0.0"
INSTALL_DIR="/opt/oreyzon"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
REPO_URL=""
REPO_REF="main"
AUTH_V2="true"
SKIP_COPY="false"
INTERACTIVE_MODE="auto"

DNSTT_INSTALL="true"
NS_SUBDOMAIN=""
NETWORK_PROFILE="balanced"
TUNNEL_MODE="socks"
VLESS_PORT="21080"
VLESS_UUID=""
MTU=""
ADAPTIVE_MTU="true"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --admin-user)
      ADMIN_USER="${2:-}"; shift 2 ;;
    --admin-pass)
      ADMIN_PASS="${2:-}"; shift 2 ;;
    --panel-port)
      PANEL_PORT="${2:-}"; shift 2 ;;
    --panel-host)
      PANEL_HOST="${2:-}"; shift 2 ;;
    --repo-url)
      REPO_URL="${2:-}"; shift 2 ;;
    --repo-ref)
      REPO_REF="${2:-}"; shift 2 ;;
    --install-dir)
      INSTALL_DIR="${2:-}"; shift 2 ;;
    --repo-dir)
      REPO_DIR="${2:-}"; shift 2 ;;
    --auth-v2)
      AUTH_V2="${2:-}"; shift 2 ;;
    --interactive)
      INTERACTIVE_MODE="true"; shift ;;
    --non-interactive)
      INTERACTIVE_MODE="false"; shift ;;
    --skip-copy)
      SKIP_COPY="true"; shift ;;
    --skip-dnstt-install)
      DNSTT_INSTALL="false"; shift ;;
    --ns-subdomain)
      NS_SUBDOMAIN="${2:-}"; shift 2 ;;
    --network-profile)
      NETWORK_PROFILE="${2:-}"; shift 2 ;;
    --tunnel-mode)
      TUNNEL_MODE="${2:-}"; shift 2 ;;
    --vless-port)
      VLESS_PORT="${2:-}"; shift 2 ;;
    --vless-uuid)
      VLESS_UUID="${2:-}"; shift 2 ;;
    --mtu)
      MTU="${2:-}"; shift 2 ;;
    --adaptive-mtu)
      ADAPTIVE_MTU="${2:-}"; shift 2 ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      die "unknown option: $1" ;;
  esac
done

require_root

command_exists python3 || die "python3 is required"
command_exists systemctl || die "systemctl is required"

if [[ "$INTERACTIVE_MODE" == "auto" ]]; then
  if [[ -t 0 && -t 1 ]]; then
    INTERACTIVE_MODE="true"
  else
    INTERACTIVE_MODE="false"
  fi
fi

if [[ "$INTERACTIVE_MODE" == "true" ]]; then
  interactive_wizard
fi

[[ -n "$ADMIN_PASS" ]] || die "--admin-pass is required (or set OREYZON_ADMIN_PASS)"
[[ "$PANEL_PORT" =~ ^[0-9]+$ ]] || die "--panel-port must be numeric"
(( PANEL_PORT >= 1 && PANEL_PORT <= 65535 )) || die "--panel-port must be 1..65535"
validate_bool "$AUTH_V2" || die "--auth-v2 must be true|false"
validate_bool "$ADAPTIVE_MTU" || die "--adaptive-mtu must be true|false"
validate_profile "$NETWORK_PROFILE" || die "--network-profile invalid"
validate_mode "$TUNNEL_MODE" || die "--tunnel-mode invalid"
if [[ "$TUNNEL_MODE" == "vless" ]]; then
  [[ "$VLESS_PORT" =~ ^[0-9]+$ ]] || die "--vless-port must be numeric"
  (( VLESS_PORT >= 1 && VLESS_PORT <= 65535 )) || die "--vless-port must be 1..65535"
  if [[ -n "$VLESS_UUID" ]]; then
    validate_uuid "$VLESS_UUID" || die "--vless-uuid invalid"
  fi
fi
[[ -z "$MTU" ]] || validate_mtu "$MTU" || die "--mtu must be 512..1232"

if [[ "$DNSTT_INSTALL" == "true" && -z "$NS_SUBDOMAIN" ]]; then
  die "--ns-subdomain is required (or use --skip-dnstt-install)"
fi

if [[ "$DNSTT_INSTALL" == "true" ]]; then
  validate_domain "$NS_SUBDOMAIN" || die "invalid --ns-subdomain format"
fi

if [[ -n "$REPO_URL" ]]; then
  command_exists git || die "git is required for --repo-url"
  TMP_CLONE_DIR="$(mktemp -d /tmp/oreyzon-src-XXXXXX)"
  trap 'rm -rf "${TMP_CLONE_DIR:-}"' EXIT
  log_info "Cloning source: $REPO_URL ($REPO_REF)"
  git clone --depth 1 --branch "$REPO_REF" "$REPO_URL" "$TMP_CLONE_DIR"
  REPO_DIR="$TMP_CLONE_DIR"
fi

[[ -d "$REPO_DIR" ]] || die "repo dir not found: $REPO_DIR"
[[ -f "$REPO_DIR/dn.sh" ]] || die "dn.sh missing in repo source: $REPO_DIR"
[[ -f "$REPO_DIR/panel/server.py" ]] || die "panel/server.py missing in repo source: $REPO_DIR"

REPO_DIR="$(to_abs "$REPO_DIR")"
mkdir -p "$INSTALL_DIR"
INSTALL_DIR="$(to_abs "$INSTALL_DIR")"

log_info "[1/7] Sync files to $INSTALL_DIR"
if [[ "$SKIP_COPY" == "true" ]]; then
  log_info "skip-copy enabled"
else
  if [[ "$REPO_DIR" == "$INSTALL_DIR" ]]; then
    log_info "source == target, skip copy"
  else
    if command_exists rsync; then
      rsync -a --delete \
        --exclude '.git' \
        --exclude '__pycache__' \
        --exclude '.pytest_cache' \
        --exclude '.mypy_cache' \
        --exclude '.ruff_cache' \
        "$REPO_DIR"/ "$INSTALL_DIR"/
    else
      rm -rf "$INSTALL_DIR"
      mkdir -p "$INSTALL_DIR"
      cp -a "$REPO_DIR"/. "$INSTALL_DIR"/
      rm -rf "$INSTALL_DIR/.git" || true
    fi
  fi
fi

chmod +x "$INSTALL_DIR/dn.sh"
if [[ -d "$INSTALL_DIR/scripts" ]]; then
  find "$INSTALL_DIR/scripts" -type f -name '*.sh' -exec chmod +x {} \;
fi

log_info "[2/7] Prepare runtime dirs"
mkdir -p /etc/dnstt/panel
chmod 750 /etc/dnstt /etc/dnstt/panel 2>/dev/null || true

log_info "[3/7] Write systemd services"
cat > /etc/systemd/system/oreyzon-agent.service <<EOF_AGENT
[Unit]
Description=Oreyzon Root Agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/python3 ${INSTALL_DIR}/panel/agent.py --cli ${INSTALL_DIR}/dn.sh
Restart=always
RestartSec=2
User=root
Group=root

[Install]
WantedBy=multi-user.target
EOF_AGENT

cat > /etc/systemd/system/oreyzon-panel.service <<EOF_PANEL
[Unit]
Description=Oreyzon Web Panel
After=network-online.target oreyzon-agent.service
Wants=network-online.target
Requires=oreyzon-agent.service

[Service]
Type=simple
ExecStart=/usr/bin/python3 ${INSTALL_DIR}/panel/server.py --host ${PANEL_HOST} --port ${PANEL_PORT}
Restart=always
RestartSec=2
User=root
Group=root
Environment=OREYZON_AUTH_V2=${AUTH_V2}
Environment=DNSTT_PANEL_DATA_DIR=/etc/dnstt/panel
Environment=OREYZON_AGENT_SOCKET=/run/oreyzon-agent.sock
Environment=OREYZON_AGENT_TOKEN_FILE=/etc/dnstt/panel/agent.token
Environment=OREYZON_DN_CLI_PATH=${INSTALL_DIR}/dn.sh

[Install]
WantedBy=multi-user.target
EOF_PANEL

log_info "[4/7] Enable/start services"
systemctl daemon-reload
systemctl enable --now oreyzon-agent.service
systemctl enable --now oreyzon-panel.service

log_info "[5/7] Bootstrap admin"
DNSTT_PANEL_DATA_DIR=/etc/dnstt/panel \
python3 "$INSTALL_DIR/panel/admin_cli.py" reset-password --username "$ADMIN_USER" --password "$ADMIN_PASS" >/dev/null

log_info "[6/7] Health check"
if command_exists curl; then
  if ! curl -fsS "http://127.0.0.1:${PANEL_PORT}/api/health" >/dev/null; then
    log_warn "panel /api/health not reachable yet. check: journalctl -u oreyzon-panel -n 200 --no-pager"
  fi
else
  log_warn "curl not found, skip panel health check"
fi

log_info "[7/7] dnstt configure/install"
if [[ "$DNSTT_INSTALL" == "true" ]]; then
  if ! bash "$INSTALL_DIR/dn.sh" api preflight >/dev/null; then
    die "dnstt preflight failed"
  fi

  install_cmd=(bash "$INSTALL_DIR/dn.sh" api install
    --ns-subdomain "$NS_SUBDOMAIN"
    --network-profile "$NETWORK_PROFILE"
    --tunnel-mode "$TUNNEL_MODE"
    --adaptive-mtu "$ADAPTIVE_MTU"
  )
  if [[ "$TUNNEL_MODE" == "vless" ]]; then
    install_cmd+=(--vless-port "$VLESS_PORT")
    if [[ -n "$VLESS_UUID" ]]; then
      install_cmd+=(--vless-uuid "$VLESS_UUID")
    fi
  fi
  if [[ -n "$MTU" ]]; then
    install_cmd+=(--mtu "$MTU")
  fi

  set +e
  install_output="$(${install_cmd[@]} 2>&1)"
  install_rc=$?
  set -e
  if [[ $install_rc -ne 0 ]]; then
    log_err "dnstt install failed"
    echo "$install_output"
    exit $install_rc
  fi
  log_info "dnstt install completed"
  if ! bash "$INSTALL_DIR/dn.sh" api service-status >/dev/null 2>&1; then
    log_warn "dnstt service-status failed. check: journalctl -u dnstt-server -n 200 --no-pager"
  fi
else
  log_info "skip-dnstt-install enabled"
fi

echo ""
echo "Oreyzon installed successfully"
echo "Panel: http://SERVER_IP:${PANEL_PORT}"
echo "Admin user: ${ADMIN_USER}"
if [[ "$DNSTT_INSTALL" == "true" ]]; then
  echo "DNSTT domain: ${NS_SUBDOMAIN}"
fi
echo ""
echo "Useful commands:"
echo "  systemctl status oreyzon-agent --no-pager"
echo "  systemctl status oreyzon-panel --no-pager"
echo "  journalctl -u oreyzon-agent -n 200 --no-pager"
echo "  journalctl -u oreyzon-panel -n 200 --no-pager"
echo "  journalctl -u dnstt-server -n 200 --no-pager"
