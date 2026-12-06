#!/usr/bin/env bash
set -euo pipefail

# Read-only health and status check for the cloud dev environment.
# Prints only explicitly allowlisted non-sensitive configuration fields.

OPENCODE_PORT="${OPENCODE_PORT:-49374}"
OPENCODE_AUTH_CHECK_PATH="${OPENCODE_AUTH_CHECK_PATH:-/api/session}"
CURL_CONNECT_TIMEOUT=5
CURL_API_MAX_TIME=10

section() {
  printf '\n=== %s ===\n' "$*"
}

is_valid_port() {
  local port="$1"
  [[ "${port}" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 ))
}

if ! is_valid_port "${OPENCODE_PORT}"; then
  printf 'ERROR: Invalid OPENCODE_PORT '\''%s'\'' (must be 1-65535).\n' "${OPENCODE_PORT}" >&2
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

section "Socket & HTTP Check"
if [[ -n "${TS_IP}" ]]; then
  printf 'Target:  http://%s:%s\n' "${TS_IP}" "${OPENCODE_PORT}"
  printf 'Socket:\n'
  ss -tlnp 2>/dev/null | grep -F "${TS_IP}:${OPENCODE_PORT}" || printf 'No matching listener found for %s:%s\n' "${TS_IP}" "${OPENCODE_PORT}"

  HTTP_CODE="$(curl -sS --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_API_MAX_TIME}" \
    -o /dev/null -w '%{http_code}' "http://${TS_IP}:${OPENCODE_PORT}" 2>/dev/null || true)"
  printf 'HTTP /:  %s\n' "${HTTP_CODE:-000}"

  AUTH_CODE="$(curl -sS --connect-timeout "${CURL_CONNECT_TIMEOUT}" --max-time "${CURL_API_MAX_TIME}" \
    -o /dev/null -w '%{http_code}' "http://${TS_IP}:${OPENCODE_PORT}${OPENCODE_AUTH_CHECK_PATH}" 2>/dev/null || true)"
  if [[ "${AUTH_CODE}" == "401" || "${AUTH_CODE}" == "403" ]]; then
    printf 'Auth (%s): %s (unauthenticated rejected)\n' "${OPENCODE_AUTH_CHECK_PATH}" "${AUTH_CODE}"
  else
    printf 'Auth (%s): %s (WARNING: expected 401 or 403)\n' "${OPENCODE_AUTH_CHECK_PATH}" "${AUTH_CODE:-000}"
  fi
else
  printf 'Skipping socket/HTTP check: Tailscale IPv4 not available.\n'
fi
