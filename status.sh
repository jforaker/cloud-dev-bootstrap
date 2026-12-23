#!/usr/bin/env bash
set -euo pipefail

# Read-only health and status check for the cloud dev environment.
# Prints only explicitly allowlisted non-sensitive configuration fields.

export PATH="${HOME}/.local/bin:${PATH}"

OPENCODE_PORT="${OPENCODE_PORT:-49374}"
OPENCODE_AUTH_CHECK_PATH="${OPENCODE_AUTH_CHECK_PATH:-/api/session}"
T3_PORT_EXPLICIT="${T3_PORT:-}"
T3_PORT="${T3_PORT:-3773}"
T3_HEALTH_PATH="${T3_HEALTH_PATH:-/.well-known/t3/environment}"
T3_AUTH_CHECK_PATH="${T3_AUTH_CHECK_PATH:-/api/orchestration/shell}"
CURL_CONNECT_TIMEOUT=5
CURL_API_MAX_TIME=10

section() {
  printf '\n=== %s ===\n' "$*"
}

is_valid_port() {
  local port="$1"
  [[ "${port}" =~ ^[0-9]{1,5}$ ]] && (( 10#${port} >= 1 && 10#${port} <= 65535 ))
}

if ! is_valid_port "${OPENCODE_PORT}"; then
  printf 'ERROR: Invalid OPENCODE_PORT '\''%s'\'' (must be 1-65535).\n' "${OPENCODE_PORT}" >&2
  exit 1
fi

if ! is_valid_port "${T3_PORT}"; then
  printf 'ERROR: Invalid T3_PORT '\''%s'\'' (must be 1-65535).\n' "${T3_PORT}" >&2
  exit 1
fi

section "System"
if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  printf 'OS:      %s\n' "${PRETTY_NAME:-unknown}"
else
  printf 'OS:      unknown\n'
fi
printf 'Arch:    %s\n' "$(uname -m)"
printf 'Uptime:  %s\n' "$(uptime -p 2>/dev/null || uptime)"
printf 'CPU:     %s cores\n' "$(nproc 2>/dev/null || echo unknown)"
printf 'Memory:\n'
free -h 2>/dev/null || true
printf 'Disk (/):\n'
df -h / 2>/dev/null || true

section "Tailscale"
if command -v systemctl >/dev/null 2>&1; then
  printf 'tailscaled: %s\n' "$(systemctl is-active tailscaled 2>/dev/null || true)"
else
  printf 'tailscaled: systemctl unavailable\n'
fi

TS_IP=""
TS_IP6=""
if command -v tailscale >/dev/null 2>&1; then
  TS_IP="$(tailscale ip -4 2>/dev/null | head -n 1 || true)"
  TS_IP6="$(tailscale ip -6 2>/dev/null | head -n 1 || true)"
  printf 'IPv4:    %s\n' "${TS_IP:-not assigned}"
  printf 'IPv6:    %s\n' "${TS_IP6:-not assigned}"
  printf '\nStatus:\n'
  tailscale status 2>/dev/null || printf 'tailscale status unavailable\n'
else
  printf 'tailscale: not installed\n'
fi

section "OpenCode"
if command -v opencode >/dev/null 2>&1; then
  printf 'Version: %s\n' "$(opencode --version 2>/dev/null || echo 'error reading version')"
  printf '\nService status:\n'
  opencode service status 2>/dev/null || printf 'opencode service status unavailable\n'

  # Explicitly allowlist non-sensitive service configuration fields only.
  CFG_HOSTNAME="$(opencode service get hostname 2>/dev/null | tr -d '[:space:]' || true)"
  CFG_PORT="$(opencode service get port 2>/dev/null | tr -dc '0-9' || true)"
  if [[ -n "$(opencode service get password 2>/dev/null | tr -d '[:space:]' || true)" ]]; then
    CFG_PASSWORD_STATE="configured"
  else
    CFG_PASSWORD_STATE="not set"
  fi

  printf '\nService config (allowlisted):\n'
  printf '  hostname: %s\n' "${CFG_HOSTNAME:-unset}"
  printf '  port:     %s\n' "${CFG_PORT:-unset}"
  printf '  password: %s\n' "${CFG_PASSWORD_STATE}"

  if [[ -n "${CFG_PORT}" ]] && is_valid_port "${CFG_PORT}"; then
    OPENCODE_PORT="${CFG_PORT}"
  fi
else
  printf 'opencode: not installed\n'
fi

section "OpenCode Socket & HTTP Check"
if ! command -v opencode >/dev/null 2>&1; then
  printf 'Skipping OpenCode socket/HTTP check: opencode is not installed.\n'
elif [[ -n "${TS_IP}" ]]; then
  printf 'Target:  http://%s:%s\n' "${TS_IP}" "${OPENCODE_PORT}"
  printf 'Socket (%s:%s):\n' "${TS_IP}" "${OPENCODE_PORT}"
  if ss -tlnp 2>/dev/null | grep -Eq "(0\.0\.0\.0|\*|\[::\]|::):${OPENCODE_PORT}([[:space:]]|$)"; then
    printf 'WARNING: OpenCode is bound to a wildcard interface on port %s!\n' "${OPENCODE_PORT}"
  fi
  ss -tlnp 2>/dev/null | grep -E "(^|[[:space:]])${TS_IP//./\\.}:${OPENCODE_PORT}([[:space:]]|$)" || printf 'No matching listener found for %s:%s\n' "${TS_IP}" "${OPENCODE_PORT}"

  HTTP_CODE="$(curl --noproxy "*" -sS --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_API_MAX_TIME}" \
    -o /dev/null -w '%{http_code}' "http://${TS_IP}:${OPENCODE_PORT}" 2>/dev/null || true)"
  printf 'HTTP /:  %s\n' "${HTTP_CODE:-000}"

  AUTH_CODE="$(curl --noproxy "*" -sS --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_API_MAX_TIME}" \
    -o /dev/null -w '%{http_code}' "http://${TS_IP}:${OPENCODE_PORT}${OPENCODE_AUTH_CHECK_PATH}" 2>/dev/null || true)"
  if [[ "${AUTH_CODE}" == "401" || "${AUTH_CODE}" == "403" ]]; then
    printf 'Auth (%s): %s (unauthenticated rejected)\n' "${OPENCODE_AUTH_CHECK_PATH}" "${AUTH_CODE}"
  else
    printf 'Auth (%s): %s (WARNING: expected 401 or 403)\n' "${OPENCODE_AUTH_CHECK_PATH}" "${AUTH_CODE:-000}"
  fi
else
  printf 'Skipping socket/HTTP check: Tailscale IPv4 not available.\n'
fi

section "T3 Code"
T3_DROPIN_DIR="${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user/t3code.service.d"
T3_BIND_HOST="${TS_IP}"
if [[ -f "${T3_DROPIN_DIR}/override.conf" ]]; then
  T3_DROPIN_HOST="$(sed -n 's/^Environment=T3CODE_HOST=//p' "${T3_DROPIN_DIR}/override.conf" 2>/dev/null | tr -d '[:space:]' || true)"
  if [[ -n "${T3_DROPIN_HOST}" ]]; then
    T3_BIND_HOST="${T3_DROPIN_HOST}"
  fi
  if [[ -z "${T3_PORT_EXPLICIT}" ]]; then
    T3_DROPIN_PORT="$(sed -n 's/^Environment=T3CODE_PORT=//p' "${T3_DROPIN_DIR}/override.conf" 2>/dev/null | tr -dc '0-9' || true)"
    if [[ -n "${T3_DROPIN_PORT}" ]] && is_valid_port "${T3_DROPIN_PORT}"; then
      T3_PORT="${T3_DROPIN_PORT}"
    fi
  fi
elif [[ -z "${T3_PORT_EXPLICIT}" && -f "${T3_DROPIN_DIR}/port.conf" ]]; then
  T3_DROPIN_PORT="$(sed -n 's/^Environment=T3CODE_PORT=//p' "${T3_DROPIN_DIR}/port.conf" 2>/dev/null | tr -dc '0-9' || true)"
  if [[ -n "${T3_DROPIN_PORT}" ]] && is_valid_port "${T3_DROPIN_PORT}"; then
    T3_PORT="${T3_DROPIN_PORT}"
  fi
fi

if command -v t3 >/dev/null 2>&1; then
  printf 'Version: %s\n' "$(t3 --version 2>/dev/null || echo 'error reading version')"

  if command -v systemctl >/dev/null 2>&1; then
    printf 't3code.service:         %s\n' "$(systemctl --user is-active t3code.service 2>/dev/null || true)"
    printf 't3code.service enabled: %s\n' "$(systemctl --user is-enabled t3code.service 2>/dev/null || true)"
  else
    printf 't3code.service:         systemctl unavailable\n'
  fi

  if command -v loginctl >/dev/null 2>&1; then
    printf 'User linger (%s): %s\n' "$(id -un)" "$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null || echo unknown)"
  else
    printf 'User linger:            loginctl unavailable\n'
  fi

  T3_STATUS_JSON="$(t3 status --json 2>/dev/null || true)"
  T3_SVC_INSTALLED="unknown"
  T3_SVC_VERSION="unknown"
  T3_CONNECT_ENABLED="unknown"
  T3_LAN_ENABLED="unknown"
  if [[ -n "${T3_STATUS_JSON}" ]] && command -v jq >/dev/null 2>&1; then
    T3_SVC_INSTALLED="$(printf '%s' "${T3_STATUS_JSON}" | jq -r 'if .service.installed == null then "unknown" else (.service.installed | tostring) end' 2>/dev/null || echo "unknown")"
    T3_SVC_VERSION="$(printf '%s' "${T3_STATUS_JSON}" | jq -r 'if .service.installedVersion == null then "unknown" else (.service.installedVersion | tostring) end' 2>/dev/null || echo "unknown")"
    T3_CONNECT_ENABLED="$(printf '%s' "${T3_STATUS_JSON}" | jq -r 'if .connect.enabled == null then "unknown" else (.connect.enabled | tostring) end' 2>/dev/null || echo "unknown")"
    T3_LAN_ENABLED="$(printf '%s' "${T3_STATUS_JSON}" | jq -r 'if .lan.enabled == null then "unknown" else (.lan.enabled | tostring) end' 2>/dev/null || echo "unknown")"
  fi

  printf '\nStatus (allowlisted):\n'
  printf '  service.installed:        %s\n' "${T3_SVC_INSTALLED}"
  printf '  service.installedVersion: %s\n' "${T3_SVC_VERSION}"
  printf '  connect.enabled:          %s\n' "${T3_CONNECT_ENABLED}"
  printf '  lan.enabled:              %s\n' "${T3_LAN_ENABLED}"
else
  printf 't3: not installed\n'
fi

if ! command -v t3 >/dev/null 2>&1; then
  printf 'Skipping T3 Code socket/HTTP check: t3 is not installed.\n'
elif [[ -n "${T3_BIND_HOST}" ]]; then
  printf '\nSocket (%s:%s):\n' "${T3_BIND_HOST}" "${T3_PORT}"
  if ss -tlnp 2>/dev/null | grep -Eq "(0\.0\.0\.0|\*|\[::\]|::):${T3_PORT}([[:space:]]|$)"; then
    printf 'WARNING: T3 Code is bound to a wildcard interface on port %s!\n' "${T3_PORT}"
  fi
  ss -tlnp 2>/dev/null | grep -E "(^|[[:space:]])${T3_BIND_HOST//./\\.}:${T3_PORT}([[:space:]]|$)" || printf 'No matching listener found for %s:%s\n' "${T3_BIND_HOST}" "${T3_PORT}"

  printf 'Target:  http://%s:%s\n' "${T3_BIND_HOST}" "${T3_PORT}"
  T3_HEALTH_CODE="$(curl --noproxy "*" -sS --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_API_MAX_TIME}" \
    -o /dev/null -w '%{http_code}' "http://${T3_BIND_HOST}:${T3_PORT}${T3_HEALTH_PATH}" 2>/dev/null || true)"
  printf 'Health (%s): %s\n' "${T3_HEALTH_PATH}" "${T3_HEALTH_CODE:-000}"

  T3_AUTH_CODE="$(curl --noproxy "*" -sS --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_API_MAX_TIME}" \
    -o /dev/null -w '%{http_code}' "http://${T3_BIND_HOST}:${T3_PORT}${T3_AUTH_CHECK_PATH}" 2>/dev/null || true)"
  if [[ "${T3_AUTH_CODE}" == "401" || "${T3_AUTH_CODE}" == "403" ]]; then
    printf 'Auth (%s): %s (unauthenticated rejected)\n' "${T3_AUTH_CHECK_PATH}" "${T3_AUTH_CODE}"
  else
    printf 'Auth (%s): %s (WARNING: expected 401 or 403)\n' "${T3_AUTH_CHECK_PATH}" "${T3_AUTH_CODE:-000}"
  fi
else
  printf 'Skipping T3 Code socket/HTTP check: bind host not available.\n'
fi

section "Muse Code"
if command -v muse >/dev/null 2>&1; then
  printf 'Binary:  %s\n' "$(command -v muse)"
  printf 'Version: %s\n' "$(muse --version 2>/dev/null | head -n 1 || echo 'error reading version')"
else
  printf 'muse: not installed\n'
fi

section "Codex CLI"
if command -v codex >/dev/null 2>&1; then
  printf 'Binary:  %s\n' "$(command -v codex)"
  printf 'Version: %s\n' "$(codex --version 2>/dev/null | head -n 1 || echo 'error reading version')"
else
  printf 'codex: not installed\n'
fi

section "Claude Code CLI"
if command -v claude >/dev/null 2>&1; then
  printf 'Binary:  %s\n' "$(command -v claude)"
  printf 'Version: %s\n' "$(claude --version 2>/dev/null | head -n 1 || echo 'error reading version')"
else
  printf 'claude: not installed\n'
fi

section "Antigravity CLI"
if command -v agy >/dev/null 2>&1; then
  printf 'Binary:  %s\n' "$(command -v agy)"
  printf 'Version: %s\n' "$(agy --version 2>/dev/null || echo 'error reading version')"
else
  printf 'Antigravity CLI is not installed.\n'
fi

section "GitLab CLI (glab)"
if command -v glab >/dev/null 2>&1; then
  printf 'Binary:  %s\n' "$(command -v glab)"
  printf 'Version: %s\n' "$(glab --version 2>/dev/null | head -n 1 || echo 'error reading version')"
else
  printf 'glab: not installed\n'
fi

section "Rex"
if command -v rex >/dev/null 2>&1; then
  printf 'Binary:  %s\n' "$(command -v rex)"
  printf 'Version: %s\n' "$(rex version 2>/dev/null | head -n 1 || echo 'error reading version')"

  XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
  export XDG_RUNTIME_DIR

  if command -v systemctl >/dev/null 2>&1; then
    printf 'rex.service (user): %s\n' "$(systemctl --user is-active rex.service 2>/dev/null || true)"
    printf 'rex.socket (user):  %s\n' "$(systemctl --user is-active rex.socket 2>/dev/null || true)"
  fi

  # Explicitly allowlist non-sensitive Rex server status fields only (no tokens, auth URLs, or secrets).
  REX_STATUS_JSON=""
  if REX_STATUS_JSON="$(rex server status --json 2>/dev/null)"; then
    REX_RUNNING="running"
    REX_PID="unknown"
    REX_SERVER_VER="unknown"
    REX_SESSIONS="unknown"
    REX_EXIT_EMPTY="unknown"
    REX_TS_STATE="unknown"
    if [[ -n "${REX_STATUS_JSON}" ]] && command -v jq >/dev/null 2>&1; then
      REX_PID="$(printf '%s' "${REX_STATUS_JSON}" | jq -r 'if .pid == null then "unknown" else (.pid | tostring) end' 2>/dev/null || echo "unknown")"
      REX_SERVER_VER="$(printf '%s' "${REX_STATUS_JSON}" | jq -r 'if .rex_version == null then "unknown" else (.rex_version | tostring) end' 2>/dev/null || echo "unknown")"
      REX_SESSIONS="$(printf '%s' "${REX_STATUS_JSON}" | jq -r 'if .session_count == null then "unknown" else (.session_count | tostring) end' 2>/dev/null || echo "unknown")"
      REX_EXIT_EMPTY="$(printf '%s' "${REX_STATUS_JSON}" | jq -r 'if .exit_empty == null then "unknown" else (.exit_empty | tostring) end' 2>/dev/null || echo "unknown")"
      REX_TS_STATE="$(printf '%s' "${REX_STATUS_JSON}" | jq -r 'if .tailscale.state == null then "unknown" else (.tailscale.state | tostring) end' 2>/dev/null || echo "unknown")"
    fi
    printf '\nServer status (allowlisted):\n'
    printf '  state:           %s\n' "${REX_RUNNING}"
    printf '  pid:             %s\n' "${REX_PID}"
    printf '  server_version:  %s\n' "${REX_SERVER_VER}"
    printf '  sessions:        %s\n' "${REX_SESSIONS}"
    printf '  exit_empty:      %s\n' "${REX_EXIT_EMPTY}"
    printf '  tailscale.state: %s\n' "${REX_TS_STATE}"
  elif REX_STATUS_TEXT="$(rex server status 2>/dev/null)"; then
    REX_PID="$(printf '%s\n' "${REX_STATUS_TEXT}" | sed -n 's/^pid:[[:space:]]*//p' | head -n 1 | tr -dc '0-9')"
    REX_SERVER_VER="$(printf '%s\n' "${REX_STATUS_TEXT}" | sed -n 's/^version:[[:space:]]*//p' | head -n 1 | tr -d '[:space:]')"
    REX_SESSIONS="$(printf '%s\n' "${REX_STATUS_TEXT}" | sed -n 's/^sessions:[[:space:]]*//p' | head -n 1 | tr -dc '0-9')"
    REX_EXIT_EMPTY="$(printf '%s\n' "${REX_STATUS_TEXT}" | sed -n 's/^exit-empty:[[:space:]]*//p' | head -n 1 | tr -d '[:space:]')"
    printf '\nServer status (allowlisted):\n'
    printf '  state:          running\n'
    printf '  pid:            %s\n' "${REX_PID:-unknown}"
    printf '  server_version: %s\n' "${REX_SERVER_VER:-unknown}"
    printf '  sessions:       %s\n' "${REX_SESSIONS:-unknown}"
    printf '  exit_empty:     %s\n' "${REX_EXIT_EMPTY:-unknown}"
  else
    printf '\nServer status (allowlisted):\n'
    printf '  state: not running\n'
  fi
else
  printf 'rex: not installed\n'
fi
