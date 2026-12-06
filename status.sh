#!/usr/bin/env bash
set -euo pipefail

# Read-only health and status check for the cloud dev environment.

OPENCODE_PORT="${OPENCODE_PORT:-49374}"

section() {
  printf '\n=== %s ===\n' "$*"
}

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
  printf '\nService config (password redacted):\n'
  opencode service get 2>/dev/null | sed -E 's/(password[[:space:]]*[:=][[:space:]]*).*/\1[REDACTED]/I' || printf 'opencode service get unavailable\n'

  CONFIGURED_PORT="$(opencode service get port 2>/dev/null | tr -dc '0-9' || true)"
  if [[ -n "${CONFIGURED_PORT}" ]]; then
    OPENCODE_PORT="${CONFIGURED_PORT}"
  fi
else
  printf 'opencode: not installed\n'
fi

section "Socket & HTTP Check"
if [[ -n "${TS_IP}" ]]; then
  printf 'Target:  http://%s:%s\n' "${TS_IP}" "${OPENCODE_PORT}"
  printf 'Socket:\n'
  ss -tlnp 2>/dev/null | grep -F "${TS_IP}:${OPENCODE_PORT}" || printf 'No matching listener found for %s:%s\n' "${TS_IP}" "${OPENCODE_PORT}"
  HTTP_CODE="$(curl -sS -o /dev/null -w '%{http_code}' "http://${TS_IP}:${OPENCODE_PORT}" 2>/dev/null || true)"
  printf 'HTTP:    %s\n' "${HTTP_CODE:-000}"
else
  printf 'Skipping socket/HTTP check: Tailscale IPv4 not available.\n'
fi
