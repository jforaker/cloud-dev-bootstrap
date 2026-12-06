#!/usr/bin/env bash
set -euo pipefail

# Reusable, idempotent cloud development environment bootstrap for Ubuntu 24.04 LTS
# (Google Antigravity VMs and standard Ubuntu 24.04 VPSes such as Hetzner Cloud).

OPENCODE_PORT="${OPENCODE_PORT:-49374}"
TAILSCALE_SSH="${TAILSCALE_SSH:-true}"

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
  curl -fsSL https://deb.nodesource.com/setup_22.x | ${SUDO} -E bash -
  DEBIAN_FRONTEND=noninteractive ${SUDO} apt-get install -y -qq nodejs
  log "Installed Node.js $(node --version) (npm $(npm --version))"
}

# 4. Install and start Tailscale, authenticate if needed
setup_tailscale() {
  if ! command -v tailscale >/dev/null 2>&1; then
    log "Installing Tailscale..."
    curl -fsSL https://tailscale.com/install.sh | sh
  else
    log "Tailscale already installed: $(tailscale version | head -n 1)"
  fi

  if command -v systemctl >/dev/null 2>&1; then
    ${SUDO} systemctl enable --now tailscaled
  else
    warn "systemctl not available; ensure tailscaled is running."
  fi

  local ts_state=""
  if ts_state="$(tailscale status --json 2>/dev/null | jq -r '.BackendState // empty')"; then
    :
  fi

  if [[ "${ts_state}" != "Running" ]]; then
    log "Tailscale is not yet authenticated (state: ${ts_state:-unknown})."
    local up_args=()
    if [[ "${TAILSCALE_SSH}" == "true" ]]; then
      up_args+=(--ssh)
    fi
    log "Running: ${SUDO:+${SUDO} }tailscale up ${up_args[*]}"
    ${SUDO} tailscale up "${up_args[@]}"
  else
    log "Tailscale is already authenticated and running."
  fi

  TS_IP="$(tailscale ip -4 2>/dev/null | head -n 1 || true)"
  if [[ -z "${TS_IP}" ]]; then
    die "Could not detect Tailscale IPv4 address. Verify 'tailscale status' and retry."
  fi
  log "Detected Tailscale IPv4: ${TS_IP}"
}

# 5. Install @opencode/cli globally via npm
install_opencode() {
  local npm_major
  npm_major="$(npm --version | cut -d. -f1)"

  local npm_prefix
  npm_prefix="$(npm prefix -g 2>/dev/null || true)"
  local npm_cmd=(npm)
  if [[ -n "${npm_prefix}" && ! -w "${npm_prefix}" && "${EUID}" -ne 0 ]]; then
    npm_cmd=(sudo npm)
  fi

  if command -v opencode >/dev/null 2>&1 && opencode --version >/dev/null 2>&1; then
    log "OpenCode CLI already installed: $(opencode --version)"
    return
  fi

  if [[ "${npm_major}" =~ ^[0-9]+$ && "${npm_major}" -ge 12 ]]; then
    log "npm v${npm_major} detected; installing @opencode/cli with --allow-scripts=@opencode/cli..."
    "${npm_cmd[@]}" install -g --allow-scripts=@opencode/cli @opencode/cli
  else
    log "Installing @opencode/cli globally..."
    "${npm_cmd[@]}" install -g @opencode/cli
    if ! opencode --version >/dev/null 2>&1; then
      warn "opencode --version failed (possible blocked postinstall); retrying with --allow-scripts=@opencode/cli..."
      "${npm_cmd[@]}" install -g --allow-scripts=@opencode/cli @opencode/cli
    fi
  fi

  if ! command -v opencode >/dev/null 2>&1 || ! opencode --version >/dev/null 2>&1; then
    die "Failed to install a working @opencode/cli binary."
  fi

  log "Installed OpenCode CLI: $(opencode --version)"
}

# 6. Configure OpenCode to bind exclusively to Tailscale IP + port, set random password
configure_opencode() {
  log "Configuring OpenCode to listen on ${TS_IP}:${OPENCODE_PORT}..."
  opencode service set hostname "${TS_IP}"
  opencode service set port "${OPENCODE_PORT}"

  # Generate a 24-character alphanumeric password without ever printing it.
  local opencode_password
  opencode_password="$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-24)"
  if [[ ${#opencode_password} -ne 24 ]]; then
    unset opencode_password
    die "Failed to generate a 24-character alphanumeric password."
  fi

  opencode service set password "${opencode_password}"
  unset opencode_password
  log "Generated and applied a new random OpenCode service password (not printed)."
}

# 7. Start or restart OpenCode and verify socket + HTTP 200
start_and_verify_opencode() {
  if opencode service status >/dev/null 2>&1; then
    log "Restarting OpenCode service..."
    opencode service restart
  else
    log "Starting OpenCode service..."
    opencode service start
  fi

  # Wait briefly for the listener to come up
  local attempt
  local http_code="000"
  for attempt in $(seq 1 15); do
    http_code="$(curl -sS -o /dev/null -w '%{http_code}' "http://${TS_IP}:${OPENCODE_PORT}" 2>/dev/null || true)"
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
}

# 8. Print a local one-time pairing URL (never --remote)
print_pairing_url() {
  log "Generating local one-time pairing URL (Tailscale-only, no --remote tunnel)..."
  opencode pair --url "http://${TS_IP}:${OPENCODE_PORT}"
}

main() {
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
