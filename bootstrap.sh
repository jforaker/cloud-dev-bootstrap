#!/usr/bin/env bash
set -euo pipefail

# Reusable, idempotent cloud development environment bootstrap for Ubuntu 24.04 LTS
# (Google Antigravity VMs and standard Ubuntu 24.04 VPSes such as Hetzner Cloud).

export PATH="${HOME}/.local/bin:${PATH}"

INSTALL_OPENCODE="${INSTALL_OPENCODE:-false}"
OPENCODE_VERSION="${OPENCODE_VERSION:-2.4.5}"
OPENCODE_PORT="${OPENCODE_PORT:-49374}"
OPENCODE_AUTH_CHECK_PATH="${OPENCODE_AUTH_CHECK_PATH:-/api/session}"
OPENCODE_ROTATE_PASSWORD="${OPENCODE_ROTATE_PASSWORD:-false}"
OPENCODE_FORCE_RESTART="${OPENCODE_FORCE_RESTART:-false}"

INSTALL_T3="${INSTALL_T3:-true}"
T3CODE_VERSION="${T3CODE_VERSION:-0.1.14}"
T3_PORT="${T3_PORT:-3773}"
T3_CONNECT="${T3_CONNECT:-false}"
T3_BROWSER_SETUP="${T3_BROWSER_SETUP:-false}"
T3_FORCE_RESTART="${T3_FORCE_RESTART:-false}"
T3_HEALTH_PATH="${T3_HEALTH_PATH:-/.well-known/t3/environment}"
T3_AUTH_CHECK_PATH="${T3_AUTH_CHECK_PATH:-/api/orchestration/shell}"

INSTALL_MUSE="${INSTALL_MUSE:-true}"
INSTALL_CODEX="${INSTALL_CODEX:-true}"
INSTALL_CLAUDE="${INSTALL_CLAUDE:-true}"
INSTALL_GLAB="${INSTALL_GLAB:-true}"
GLAB_VERSION="${GLAB_VERSION:-1.135.0}"
INSTALL_REX="${INSTALL_REX:-true}"

DEV_DIR="${DEV_DIR:-${HOME}/dev}"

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
  local name="$1"
  local port="$2"
  if [[ ! "${port}" =~ ^[0-9]+$ ]] || (( port < 1 || port > 65535 )); then
    die "Invalid ${name} '${port}': must be an integer between 1 and 65535."
  fi
}

ensure_local_bin_path() {
  mkdir -p "${HOME}/.local/bin"

  local rc_file
  for rc_file in "${HOME}/.profile" "${HOME}/.bashrc"; do
    if [[ -f "${rc_file}" ]] && grep -Fq '.local/bin' "${rc_file}"; then
      continue
    fi
    # shellcheck disable=SC2016
    printf '\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "${rc_file}"
    log "Added ~/.local/bin to PATH in ${rc_file}."
  done
}

verify_bound_socket() {
  local service_name="$1"
  local expected_host="$2"
  local port="$3"

  local listeners
  listeners="$(ss -tlnp 2>/dev/null || true)"

  if printf '%s\n' "${listeners}" | grep -Eq "(0\.0\.0\.0|\*|\[::\]|::):${port}([[:space:]]|$)"; then
    printf '%s\n' "${listeners}" | grep -E ":${port}([[:space:]]|$)" >&2 || true
    die "${service_name} is bound to a wildcard/non-private interface on port ${port}; expected ${expected_host}:${port} only."
  fi

  local matching
  matching="$(printf '%s\n' "${listeners}" | grep -E "(^|[[:space:]])${expected_host//./\\.}:${port}([[:space:]]|$)" || true)"
  if [[ -z "${matching}" ]]; then
    die "${service_name} is not listening on expected address ${expected_host}:${port}."
  fi

  log "Verified ${service_name} listening exclusively on ${expected_host}:${port}:"
  printf '%s\n' "${matching}"
}

extract_t3_version() {
  local raw
  raw="$(t3 --version 2>/dev/null | head -n 1 || true)"
  raw="$(printf '%s' "${raw}" | sed -E 's/^[[:space:]]*t3(code)?[[:space:]]+//I; s/^v//; s/[[:space:]].*$//')"
  printf '%s' "${raw}"
}

ensure_systemd_linger() {
  if ! command -v loginctl >/dev/null 2>&1; then
    warn "loginctl not available; cannot enable systemd user lingering for reboot persistence."
    return
  fi

  local user_name
  user_name="$(id -un)"
  local linger_state=""
  linger_state="$(loginctl show-user "${user_name}" -p Linger --value 2>/dev/null || true)"

  if [[ "${linger_state}" == "yes" ]]; then
    log "Systemd user lingering already enabled for ${user_name} (service survives reboot)."
    return
  fi

  if ${SUDO} loginctl enable-linger "${user_name}" 2>/dev/null; then
    linger_state="$(loginctl show-user "${user_name}" -p Linger --value 2>/dev/null || true)"
    if [[ "${linger_state}" == "yes" ]]; then
      log "Enabled systemd user lingering for ${user_name} (user services survive reboot without interactive login)."
    else
      warn "Ran loginctl enable-linger for ${user_name}, but Linger reports '${linger_state:-unknown}'."
    fi
  else
    warn "Could not enable systemd user lingering via loginctl (systemd-logind may not be active in this environment)."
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
    fzf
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

  OPENCODE_CHANGED="true"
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
    OPENCODE_CHANGED="true"
  else
    log "OpenCode hostname already set to ${TS_IP}."
  fi

  if [[ "${current_port}" != "${OPENCODE_PORT}" ]]; then
    log "Setting OpenCode port to ${OPENCODE_PORT}..."
    opencode service set port "${OPENCODE_PORT}"
    OPENCODE_CHANGED="true"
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
  OPENCODE_CHANGED="true"
  log "Generated and applied a new random OpenCode service password (not printed)."
}

# 7. Start or restart OpenCode only when needed, then verify socket, HTTP 200, and auth enforcement
start_and_verify_opencode() {
  if opencode service status >/dev/null 2>&1; then
    if [[ "${OPENCODE_CHANGED}" == "true" || "${OPENCODE_FORCE_RESTART}" == "true" ]]; then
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

  verify_bound_socket "OpenCode" "${TS_IP}" "${OPENCODE_PORT}"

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

# 8. Install pinned T3 Code CLI and verify exact version match
install_t3() {
  local installed_version=""

  if command -v t3 >/dev/null 2>&1; then
    installed_version="$(extract_t3_version)"
    if [[ "${installed_version}" == "${T3CODE_VERSION}" ]]; then
      log "T3 Code CLI already at exact pinned version: ${installed_version}"
      return
    fi
    log "Installed T3 Code CLI version '${installed_version:-unknown}' differs from pinned '${T3CODE_VERSION}'; installing..."
  else
    log "Installing T3 Code CLI v${T3CODE_VERSION}..."
  fi

  curl -fsSL --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_DOWNLOAD_MAX_TIME}" \
    https://t3.codes/install.sh | T3CODE_VERSION="${T3CODE_VERSION}" sh

  if ! command -v t3 >/dev/null 2>&1; then
    die "Failed to install T3 Code CLI (v${T3CODE_VERSION}): 't3' binary not found."
  fi

  installed_version="$(extract_t3_version)"
  if [[ "${installed_version}" != "${T3CODE_VERSION}" ]]; then
    die "Installed T3 Code CLI version '${installed_version:-unknown}' does not exactly match requested pinned version '${T3CODE_VERSION}'."
  fi

  T3_CHANGED="true"
  log "Installed T3 Code CLI exact version: ${installed_version}"
}

# 9. Configure T3 Code service idempotently with private-only bind, linger, optional browser setup, and verify socket/health/auth
setup_and_verify_t3() {
  ensure_systemd_linger

  local status_json=""
  status_json="$(t3 status --json 2>/dev/null || true)"

  local svc_installed="false"
  local lan_enabled="false"
  local connect_enabled="false"
  if [[ -n "${status_json}" ]]; then
    svc_installed="$(printf '%s' "${status_json}" | jq -r 'if .service.installed == null then "false" else (.service.installed | tostring) end' 2>/dev/null || printf 'false')"
    lan_enabled="$(printf '%s' "${status_json}" | jq -r 'if .lan.enabled == null then "false" else (.lan.enabled | tostring) end' 2>/dev/null || printf 'false')"
    connect_enabled="$(printf '%s' "${status_json}" | jq -r 'if .connect.enabled == null then "false" else (.connect.enabled | tostring) end' 2>/dev/null || printf 'false')"
  fi

  # Never bind 0.0.0.0 (--lan): bind strictly to the Tailscale IPv4 when T3_CONNECT=false,
  # or to 127.0.0.1 when T3_CONNECT=true (so T3 Connect's local tunnel reaches loopback without exposing public NICs).
  local t3_bind_host="${TS_IP}"
  local desired_connect="false"
  local connect_flag="--no-connect"
  if [[ "${T3_CONNECT}" == "true" ]]; then
    t3_bind_host="127.0.0.1"
    desired_connect="true"
    connect_flag="--connect"
  fi

  local dropin_dir="${HOME}/.config/systemd/user/t3code.service.d"
  local dropin_file="${dropin_dir}/override.conf"
  local legacy_port_dropin="${dropin_dir}/port.conf"
  local desired_dropin
  desired_dropin="$(printf '[Service]\nEnvironment=T3CODE_HOST=%s\nEnvironment=T3CODE_PORT=%s\n' "${t3_bind_host}" "${T3_PORT}")"

  local current_dropin=""
  if [[ -f "${dropin_file}" ]]; then
    current_dropin="$(cat "${dropin_file}")"
  fi

  local dropin_updated="false"
  if [[ -f "${legacy_port_dropin}" ]]; then
    rm -f "${legacy_port_dropin}"
    dropin_updated="true"
  fi
  if [[ "${current_dropin}" != "${desired_dropin}" ]]; then
    mkdir -p "${dropin_dir}"
    printf '%s\n' "${desired_dropin}" > "${dropin_file}"
    dropin_updated="true"
  fi

  if [[ "${dropin_updated}" == "true" ]]; then
    if command -v systemctl >/dev/null 2>&1; then
      systemctl --user daemon-reload
    fi
    T3_CHANGED="true"
    log "Configured private-only T3 Code bind (${t3_bind_host}:${T3_PORT}) in ${dropin_file}."
  else
    log "T3 Code bind override already set to ${t3_bind_host}:${T3_PORT}."
  fi

  if [[ "${svc_installed}" != "true" || "${lan_enabled}" != "false" || "${connect_enabled}" != "${desired_connect}" ]]; then
    log "Configuring T3 Code service: t3 up --no-lan ${connect_flag} --yes"
    t3 up --no-lan "${connect_flag}" --yes
    if [[ "${svc_installed}" == "true" && ( "${T3_CHANGED}" == "true" || "${T3_FORCE_RESTART}" == "true" ) ]]; then
      log "Restarting T3 Code service to apply changes..."
      t3 service restart
    elif [[ "${T3_FORCE_RESTART}" == "true" ]]; then
      log "Restarting T3 Code service (T3_FORCE_RESTART=true)..."
      t3 service restart
    fi
  elif [[ "${T3_CHANGED}" == "true" || "${T3_FORCE_RESTART}" == "true" ]]; then
    log "Restarting T3 Code service to apply changes..."
    t3 service restart
  elif command -v systemctl >/dev/null 2>&1 && ! systemctl --user is-active --quiet t3code.service 2>/dev/null; then
    log "Starting stopped T3 Code service..."
    systemctl --user start t3code.service
  else
    log "T3 Code service already running with matching config; preserving active sessions."
  fi

  if command -v systemctl >/dev/null 2>&1; then
    if ! systemctl --user is-enabled --quiet t3code.service 2>/dev/null; then
      systemctl --user enable t3code.service 2>/dev/null || warn "Could not enable t3code.service for automatic startup on boot."
    fi
  fi

  if [[ "${T3_BROWSER_SETUP}" == "true" ]]; then
    log "Running T3 Code browser setup (Chromium sandbox + fonts/libs)..."
    t3 browser setup
  fi

  # Wait briefly for T3 Code listener to come up
  local health_url="http://${t3_bind_host}:${T3_PORT}${T3_HEALTH_PATH}"
  local http_code="000"
  for _ in $(seq 1 15); do
    http_code="$(curl -sS --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_API_MAX_TIME}" \
      -o /dev/null -w '%{http_code}' "${health_url}" 2>/dev/null || true)"
    if [[ "${http_code}" == "200" ]]; then
      break
    fi
    sleep 1
  done

  verify_bound_socket "T3 Code" "${t3_bind_host}" "${T3_PORT}"

  if [[ "${http_code}" == "200" ]]; then
    log "T3 Code health check passed: ${health_url} returned ${http_code}."
  else
    die "T3 Code health check failed: ${health_url} returned ${http_code} (expected 200)."
  fi

  # Verify protected API endpoint rejects unauthenticated requests
  local auth_url="http://${t3_bind_host}:${T3_PORT}${T3_AUTH_CHECK_PATH}"
  local auth_code
  auth_code="$(curl -sS --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_API_MAX_TIME}" \
    -o /dev/null -w '%{http_code}' "${auth_url}" 2>/dev/null || true)"
  if [[ "${auth_code}" == "401" || "${auth_code}" == "403" ]]; then
    log "T3 Code auth check passed: unauthenticated GET ${auth_url} rejected with HTTP ${auth_code}."
  else
    die "T3 Code auth check failed: unauthenticated GET ${auth_url} returned HTTP ${auth_code} (expected 401 or 403)."
  fi
}

# 10. Print local one-time OpenCode pairing URL (never --remote)
print_pairing_url() {
  log "Generating local one-time OpenCode pairing URL (Tailscale-only, no --remote tunnel)..."
  opencode pair --url "http://${TS_IP}:${OPENCODE_PORT}"
}

# 11. Install Muse Code CLI idempotently (interactive 'muse login' is left to the user)
install_muse() {
  if command -v muse >/dev/null 2>&1 && muse --version >/dev/null 2>&1; then
    log "Muse Code CLI already installed: $(muse --version | head -n 1)"
    return
  fi

  log "Installing Muse Code CLI..."
  curl -fsSL --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_DOWNLOAD_MAX_TIME}" \
    https://dev.meta.ai/install.sh | bash

  if ! command -v muse >/dev/null 2>&1 || ! muse --version >/dev/null 2>&1; then
    die "Failed to install a working Muse Code CLI binary ('muse')."
  fi

  log "Installed Muse Code CLI: $(muse --version | head -n 1)"
}

# 12. Install Codex CLI (@openai/codex) idempotently (interactive 'codex login --device-auth' is left to the user)
install_codex() {
  if command -v codex >/dev/null 2>&1 && codex --version >/dev/null 2>&1; then
    log "Codex CLI already installed: $(codex --version | head -n 1)"
    return
  fi

  local npm_prefix
  npm_prefix="$(npm prefix -g 2>/dev/null || true)"
  local npm_cmd=(npm)
  if [[ -n "${npm_prefix}" && ! -w "${npm_prefix}" && "${EUID}" -ne 0 ]]; then
    npm_cmd=(sudo npm)
  fi

  log "Installing @openai/codex globally..."
  "${npm_cmd[@]}" install -g @openai/codex

  if ! command -v codex >/dev/null 2>&1 || ! codex --version >/dev/null 2>&1; then
    die "Failed to install a working @openai/codex binary ('codex')."
  fi

  log "Installed Codex CLI: $(codex --version | head -n 1)"
}

# 13. Install Claude Code CLI (@anthropic-ai/claude-code) idempotently (interactive 'claude auth login' is left to the user)
install_claude() {
  if command -v claude >/dev/null 2>&1 && claude --version >/dev/null 2>&1; then
    log "Claude Code CLI already installed: $(claude --version | head -n 1)"
    return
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
    log "npm v${npm_major} detected; installing @anthropic-ai/claude-code with --allow-scripts=@anthropic-ai/claude-code..."
    "${npm_cmd[@]}" install -g --allow-scripts=@anthropic-ai/claude-code @anthropic-ai/claude-code
  else
    log "Installing @anthropic-ai/claude-code globally..."
    "${npm_cmd[@]}" install -g @anthropic-ai/claude-code
    if ! claude --version >/dev/null 2>&1; then
      warn "claude --version failed (possible blocked postinstall); retrying with --allow-scripts=@anthropic-ai/claude-code..."
      "${npm_cmd[@]}" install -g --allow-scripts=@anthropic-ai/claude-code @anthropic-ai/claude-code
    fi
  fi

  if ! command -v claude >/dev/null 2>&1 || ! claude --version >/dev/null 2>&1; then
    die "Failed to install a working @anthropic-ai/claude-code binary ('claude')."
  fi

  log "Installed Claude Code CLI: $(claude --version | head -n 1)"
}

# 14. Install GitLab CLI (glab) from official .deb release idempotently (interactive 'glab auth login' is left to the user)
install_glab() {
  local current_version=""
  if command -v glab >/dev/null 2>&1; then
    current_version="$(glab --version 2>/dev/null | head -n 1 || true)"
  fi

  if [[ -n "${current_version}" && "${current_version}" == *"${GLAB_VERSION}"* ]]; then
    log "GitLab CLI already installed: ${current_version}"
  else
    local arch deb_arch
    arch="$(uname -m)"
    case "${arch}" in
      x86_64)
        deb_arch="amd64"
        ;;
      aarch64|arm64)
        deb_arch="arm64"
        ;;
      *)
        die "Unsupported architecture for glab: ${arch}"
        ;;
    esac

    local deb_url="https://gitlab.com/gitlab-org/cli/-/releases/v${GLAB_VERSION}/downloads/glab_${GLAB_VERSION}_linux_${deb_arch}.deb"
    local tmp_deb
    tmp_deb="$(mktemp --suffix=.deb)"

    log "Installing GitLab CLI (glab v${GLAB_VERSION}, ${deb_arch})..."
    curl -fsSL --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_DOWNLOAD_MAX_TIME}" \
      -o "${tmp_deb}" "${deb_url}"
    ${SUDO} dpkg -i "${tmp_deb}"
    rm -f "${tmp_deb}"

    if ! command -v glab >/dev/null 2>&1 || ! glab --version >/dev/null 2>&1; then
      die "Failed to install a working GitLab CLI binary ('glab')."
    fi

    log "Installed GitLab CLI: $(glab --version | head -n 1)"
  fi

  local expected_helper="!glab auth git-credential"
  local current_helper=""
  current_helper="$(git config --global --get credential.https://gitlab.com.helper 2>/dev/null || true)"
  if [[ "${current_helper}" != "${expected_helper}" ]]; then
    git config --global credential.https://gitlab.com.helper "${expected_helper}"
    log "Configured git credential helper for https://gitlab.com."
  fi
}

# 15. Install and configure Rex Linux server idempotently
install_and_setup_rex() {
  if command -v rex >/dev/null 2>&1 && rex version >/dev/null 2>&1; then
    log "Rex already installed: $(rex version | head -n 1)"
  else
    log "Installing Rex via official Linux install script..."
    curl -fsSL --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_DOWNLOAD_MAX_TIME}" \
      https://pkgs.superlogical.com/rex/install.sh | sh

    if ! command -v rex >/dev/null 2>&1 || ! rex version >/dev/null 2>&1; then
      die "Failed to install a working Rex binary ('rex')."
    fi
    log "Installed Rex: $(rex version | head -n 1)"
  fi

  XDG_RUNTIME_DIR="/run/user/$(id -u)"
  export XDG_RUNTIME_DIR
  ensure_systemd_linger

  if command -v systemctl >/dev/null 2>&1; then
    for _ in $(seq 1 15); do
      if systemctl --user show-environment >/dev/null 2>&1; then
        break
      fi
      sleep 1
    done
  fi

  if rex server status >/dev/null 2>&1; then
    log "Rex server is already running; skipping 'rex server install' to preserve existing Rex sessions."
  else
    if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]] && systemctl --user show-environment >/dev/null 2>&1; then
      log "Installing and starting personal Rex systemd user server..."
      rex server install
    else
      warn "systemd user manager unavailable; starting personal Rex server directly with 'rex server start'..."
      rex server start
    fi
  fi

  local rex_ver=""
  rex_ver="$(rex version | head -n 1)"
  log "Verified Rex version: ${rex_ver}"

  local rex_status_json=""
  if ! rex_status_json="$(rex server status --json 2>/dev/null)"; then
    rex server status >/dev/null 2>&1 || die "Rex server status check failed."
    log "Verified Rex server is running."
  else
    local rex_pid=""
    local rex_sessions=""
    rex_pid="$(printf '%s' "${rex_status_json}" | jq -r '.pid // "unknown"' 2>/dev/null || printf 'unknown')"
    rex_sessions="$(printf '%s' "${rex_status_json}" | jq -r 'if .session_count == null then "unknown" else (.session_count | tostring) end' 2>/dev/null || printf 'unknown')"
    log "Verified Rex server status: running (pid: ${rex_pid}, sessions: ${rex_sessions})."
  fi
}

main() {
  OPENCODE_CHANGED="false"
  T3_CHANGED="false"

  validate_port "OPENCODE_PORT" "${OPENCODE_PORT}"
  validate_port "T3_PORT" "${T3_PORT}"
  if [[ "${INSTALL_OPENCODE}" == "true" && "${INSTALL_T3}" == "true" && "${OPENCODE_PORT}" == "${T3_PORT}" ]]; then
    die "OPENCODE_PORT and T3_PORT cannot be the same (${OPENCODE_PORT}) when both OpenCode and T3 Code are enabled."
  fi

  detect_platform
  ensure_local_bin_path
  mkdir -p "${DEV_DIR}"
  log "Ensured development directory exists: ${DEV_DIR}"
  install_dev_tools
  install_node
  setup_tailscale

  if [[ "${INSTALL_T3}" == "true" ]]; then
    install_t3
    setup_and_verify_t3
    log "Run './pair.sh' (or './pair.sh t3') to generate a one-time T3 Code pairing URL over Tailscale."
  else
    log "Skipping T3 Code setup (INSTALL_T3=${INSTALL_T3})."
  fi

  if [[ "${INSTALL_OPENCODE}" == "true" ]]; then
    install_opencode
    configure_opencode
    start_and_verify_opencode
    print_pairing_url
  else
    log "Skipping OpenCode setup (INSTALL_OPENCODE=${INSTALL_OPENCODE})."
  fi

  if [[ "${INSTALL_REX}" == "true" ]]; then
    install_and_setup_rex
    log "Connect Rex over Tailscale SSH via: ssh://$(id -un)@${TS_IP}"
  else
    log "Skipping Rex setup (INSTALL_REX=${INSTALL_REX})."
  fi

  if [[ "${INSTALL_MUSE}" == "true" ]]; then
    install_muse
    log "Run 'muse login' interactively on the host to authenticate Muse Code."
  else
    log "Skipping Muse Code CLI setup (INSTALL_MUSE=${INSTALL_MUSE})."
  fi

  if [[ "${INSTALL_CODEX}" == "true" ]]; then
    install_codex
    log "Run 'codex login --device-auth' interactively on the host to authenticate Codex."
  else
    log "Skipping Codex CLI setup (INSTALL_CODEX=${INSTALL_CODEX})."
  fi

  if [[ "${INSTALL_CLAUDE}" == "true" ]]; then
    install_claude
    log "Run 'claude auth login' interactively on the host to authenticate Claude Code."
  else
    log "Skipping Claude Code CLI setup (INSTALL_CLAUDE=${INSTALL_CLAUDE})."
  fi

  if [[ "${INSTALL_GLAB}" == "true" ]]; then
    install_glab
    log "Run 'glab auth login' interactively on the host to authenticate GitLab CLI."
  else
    log "Skipping GitLab CLI (glab) setup (INSTALL_GLAB=${INSTALL_GLAB})."
  fi

  log "Bootstrap complete."
}

main "$@"
