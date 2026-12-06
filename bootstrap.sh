#!/usr/bin/env bash
set -euo pipefail

# Reusable, idempotent cloud development environment bootstrap for Ubuntu 24.04 LTS
# (Google Antigravity VMs and standard Ubuntu 24.04 VPSes such as Hetzner Cloud).

OPENCODE_VERSION="${OPENCODE_VERSION:-2.4.5}"
OPENCODE_PORT="${OPENCODE_PORT:-49374}"
OPENCODE_AUTH_CHECK_PATH="${OPENCODE_AUTH_CHECK_PATH:-/api/session}"
OPENCODE_ROTATE_PASSWORD="${OPENCODE_ROTATE_PASSWORD:-false}"
OPENCODE_FORCE_RESTART="${OPENCODE_FORCE_RESTART:-false}"
TAILSCALE_SSH="${TAILSCALE_SSH:-true}"
TAILSCALE_HOSTNAME="${TAILSCALE_HOSTNAME:-}"

CURL_CONNECT_TIMEOUT=5
CURL_API_MAX_TIME=10
CURL_DOWNLOAD_MAX_TIME=60

if [[ "${EUID}" -ne 0 ]]; then
  SUDO="sudo"
else
  SUDO=""
fi

log() {
  printf '[bootstrap] %s\n' "$*"
}

warn() {
  printf '[bootstrap] WARNING: %s\n' "$*" >&2
}

die() {
  printf '[bootstrap] ERROR: %s\n' "$*" >&2
  exit 1
}

validate_port() {
  local port="$1"
  if [[ ! "${port}" =~ ^[0-9]+$ ]] || (( port < 1 || port > 65535 )); then
    die "Invalid OPENCODE_PORT '${port}': must be an integer between 1 and 65535."
  fi
}

# 1. Detect OS and architecture
detect_platform() {
  if [[ ! -r /etc/os-release ]]; then
    die "/etc/os-release not found; unsupported operating system."
  fi

  # shellcheck disable=SC1091
  . /etc/os-release
  ARCH="$(uname -m)"

  log "Detected OS: ${PRETTY_NAME:-${ID:-unknown} ${VERSION_ID:-unknown}} (${ARCH})"

  if [[ "${ID:-}" != "ubuntu" || "${VERSION_ID:-}" != "24.04" ]]; then
    warn "This bootstrap targets Ubuntu 24.04 LTS; continuing on ${PRETTY_NAME:-unknown}."
  fi
}

# 2. Install missing base dev tools via apt-get
install_dev_tools() {
  local required_pkgs=(
    curl
    git
    jq
    tmux
    openssl
    iproute2
    gnupg
  )
  local missing_pkgs=()
  local pkg

  for pkg in "${required_pkgs[@]}"; do
    if ! dpkg -s "${pkg}" >/dev/null 2>&1; then
      missing_pkgs+=("${pkg}")
    fi
  done

  if [[ ${#missing_pkgs[@]} -gt 0 ]]; then
    log "Installing missing packages: ${missing_pkgs[*]}"
    ${SUDO} apt-get update -qq
    DEBIAN_FRONTEND=noninteractive ${SUDO} apt-get install -y -qq "${missing_pkgs[@]}"
  else
    log "All required base packages are already installed."
  fi
}

# 3. Install Node.js 22 LTS via NodeSource if node or npm is missing
install_node() {
  if command -v node >/dev/null 2>&1 && command -v npm >/dev/null 2>&1; then
    log "Node.js already installed: $(node --version) (npm $(npm --version))"
    return
  fi

  log "Installing Node.js 22 LTS via NodeSource..."
  curl -fsSL --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_DOWNLOAD_MAX_TIME}" \
    https://deb.nodesource.com/setup_22.x | ${SUDO} -E bash -
  DEBIAN_FRONTEND=noninteractive ${SUDO} apt-get install -y -qq nodejs
  log "Installed Node.js $(node --version) (npm $(npm --version))"
}

# 4. Install and start Tailscale, authenticate if needed
setup_tailscale() {
  if ! command -v tailscale >/dev/null 2>&1; then
    log "Installing Tailscale..."
    curl -fsSL --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_DOWNLOAD_MAX_TIME}" \
      https://tailscale.com/install.sh | sh
  else
    log "Tailscale already installed: $(tailscale version | head -n 1)"
  fi

  if command -v systemctl >/dev/null 2>&1; then
    ${SUDO} systemctl enable --now tailscaled
  else
    warn "systemctl not available; ensure tailscaled is running."
  fi

  local ts_state=""
  ts_state="$(tailscale status --json 2>/dev/null | jq -r '.BackendState // empty' || true)"

  if [[ "${ts_state}" != "Running" ]]; then
    log "Tailscale is not yet authenticated (state: ${ts_state:-unknown})."
    local up_args=()
    if [[ "${TAILSCALE_SSH}" == "true" ]]; then
      up_args+=(--ssh)
    fi
    if [[ -n "${TAILSCALE_HOSTNAME}" ]]; then
      up_args+=(--hostname="${TAILSCALE_HOSTNAME}")
    fi
    log "Running: ${SUDO:+${SUDO} }tailscale up ${up_args[*]}"
    ${SUDO} tailscale up "${up_args[@]}"
  else
    log "Tailscale is already authenticated and running."
    if [[ -n "${TAILSCALE_HOSTNAME}" ]]; then
      local current_ts_hostname=""
      current_ts_hostname="$(tailscale status --json 2>/dev/null | jq -r '.Self.HostName // empty' || true)"
      if [[ "${current_ts_hostname}" != "${TAILSCALE_HOSTNAME}" ]]; then
        log "Setting Tailscale hostname to ${TAILSCALE_HOSTNAME}..."
        ${SUDO} tailscale set --hostname="${TAILSCALE_HOSTNAME}"
      else
        log "Tailscale hostname already set to ${TAILSCALE_HOSTNAME}."
      fi
    fi
  fi

  TS_IP="$(tailscale ip -4 2>/dev/null | head -n 1 || true)"
  if [[ -z "${TS_IP}" ]]; then
    die "Could not detect Tailscale IPv4 address. Verify 'tailscale status' and retry."
  fi
  log "Detected Tailscale IPv4: ${TS_IP}"
}

# 5. Install pinned @opencode/cli globally via npm
install_opencode() {
  local pkg_spec="@opencode/cli@${OPENCODE_VERSION}"
  local installed_version=""

  if command -v opencode >/dev/null 2>&1; then
    installed_version="$(opencode --version 2>/dev/null || true)"
    if [[ -n "${installed_version}" && "${installed_version}" == *"${OPENCODE_VERSION}"* ]]; then
      log "OpenCode CLI already at pinned version: ${installed_version}"
      return
    fi
  fi

  local npm_major
  npm_major="$(npm --version | cut -d. -f1)"

  local npm_prefix
  npm_prefix="$(npm prefix -g 2>/dev/null || true)"
  local npm_cmd=(npm)
  if [[ -n "${npm_prefix}" && ! -w "${npm_prefix}" && "${EUID}" -ne 0 ]]; then
    npm_cmd=(sudo npm)
  fi

  if [[ "${npm_major}" =~ ^[0-9]+$ && "${npm_major}" -ge 12 ]]; then
    log "npm v${npm_major} detected; installing ${pkg_spec} with --allow-scripts=@opencode/cli..."
    "${npm_cmd[@]}" install -g --allow-scripts=@opencode/cli "${pkg_spec}"
  else
    log "Installing ${pkg_spec} globally..."
    "${npm_cmd[@]}" install -g "${pkg_spec}"
    if ! opencode --version >/dev/null 2>&1; then
      warn "opencode --version failed (possible blocked postinstall); retrying with --allow-scripts=@opencode/cli..."
      "${npm_cmd[@]}" install -g --allow-scripts=@opencode/cli "${pkg_spec}"
    fi
  fi

  if ! command -v opencode >/dev/null 2>&1 || ! opencode --version >/dev/null 2>&1; then
    die "Failed to install a working ${pkg_spec} binary."
  fi

  CONFIG_CHANGED="true"
  log "Installed OpenCode CLI: $(opencode --version)"
}

# 6. Configure OpenCode idempotently (preserve existing password unless rotation requested)
configure_opencode() {
  local current_hostname=""
  local current_port=""
  current_hostname="$(opencode service get hostname 2>/dev/null | tr -d '[:space:]' || true)"
  current_port="$(opencode service get port 2>/dev/null | tr -dc '0-9' || true)"

  if [[ "${current_hostname}" != "${TS_IP}" ]]; then
    log "Setting OpenCode hostname to ${TS_IP}..."
    opencode service set hostname "${TS_IP}"
    CONFIG_CHANGED="true"
  else
    log "OpenCode hostname already set to ${TS_IP}."
  fi

  if [[ "${current_port}" != "${OPENCODE_PORT}" ]]; then
    log "Setting OpenCode port to ${OPENCODE_PORT}..."
    opencode service set port "${OPENCODE_PORT}"
    CONFIG_CHANGED="true"
  else
    log "OpenCode port already set to ${OPENCODE_PORT}."
  fi

  local has_password="false"
  if [[ -n "$(opencode service get password 2>/dev/null | tr -d '[:space:]' || true)" ]]; then
    has_password="true"
  fi

  if [[ "${has_password}" == "true" && "${OPENCODE_ROTATE_PASSWORD}" != "true" ]]; then
    log "Existing OpenCode service password preserved (set OPENCODE_ROTATE_PASSWORD=true to rotate)."
    return
  fi

  # Generate a 24-character alphanumeric password without ever printing it.
  local opencode_password
  opencode_password="$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-24)"
  if [[ ${#opencode_password} -ne 24 ]]; then
    unset opencode_password
    die "Failed to generate a 24-character alphanumeric password."
  fi

  opencode service set password "${opencode_password}"
  unset opencode_password
  CONFIG_CHANGED="true"
  log "Generated and applied a new random OpenCode service password (not printed)."
}

# 7. Start or restart OpenCode only when needed, then verify socket, HTTP 200, and auth enforcement
start_and_verify_opencode() {
  if opencode service status >/dev/null 2>&1; then
    if [[ "${CONFIG_CHANGED}" == "true" || "${OPENCODE_FORCE_RESTART}" == "true" ]]; then
      log "Restarting OpenCode service to apply changes..."
      opencode service restart
    else
      log "OpenCode service already running with matching config; preserving active sessions."
    fi
  else
    log "Starting OpenCode service..."
    opencode service start
  fi

  # Wait briefly for the listener to come up
  local http_code="000"
  for _ in $(seq 1 15); do
    http_code="$(curl -sS --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_API_MAX_TIME}" \
      -o /dev/null -w '%{http_code}' "http://${TS_IP}:${OPENCODE_PORT}" 2>/dev/null || true)"
    if [[ "${http_code}" == "200" ]]; then
      break
    fi
    sleep 1
  done

  log "Verifying listening socket on ${TS_IP}:${OPENCODE_PORT}..."
  if ss -tlnp 2>/dev/null | grep -F "${TS_IP}:${OPENCODE_PORT}" >/dev/null 2>&1; then
    ss -tlnp 2>/dev/null | grep -F "${TS_IP}:${OPENCODE_PORT}"
  else
    warn "Socket ${TS_IP}:${OPENCODE_PORT} not found in 'ss -tlnp' output."
  fi

  if [[ "${http_code}" == "200" ]]; then
    log "HTTP health check passed: http://${TS_IP}:${OPENCODE_PORT} returned ${http_code}."
  else
    die "HTTP health check failed: http://${TS_IP}:${OPENCODE_PORT} returned ${http_code} (expected 200)."
  fi

  # Verify protected API endpoint rejects unauthenticated requests
  local auth_url="http://${TS_IP}:${OPENCODE_PORT}${OPENCODE_AUTH_CHECK_PATH}"
  local auth_code
  auth_code="$(curl -sS --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_API_MAX_TIME}" \
    -o /dev/null -w '%{http_code}' "${auth_url}" 2>/dev/null || true)"
  if [[ "${auth_code}" == "401" || "${auth_code}" == "403" ]]; then
    log "Auth check passed: unauthenticated GET ${auth_url} rejected with HTTP ${auth_code}."
  else
    die "Auth check failed: unauthenticated GET ${auth_url} returned HTTP ${auth_code} (expected 401 or 403)."
  fi
}

# 8. Print a local one-time pairing URL (never --remote)
print_pairing_url() {
  log "Generating local one-time pairing URL (Tailscale-only, no --remote tunnel)..."
  opencode pair --url "http://${TS_IP}:${OPENCODE_PORT}"
}

main() {
  CONFIG_CHANGED="false"
  validate_port "${OPENCODE_PORT}"
  detect_platform
  install_dev_tools
  install_node
  setup_tailscale
  install_opencode
  configure_opencode
  start_and_verify_opencode
  print_pairing_url
  log "Bootstrap complete."
}

main "$@"
