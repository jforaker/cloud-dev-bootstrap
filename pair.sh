#!/usr/bin/env bash
set -euo pipefail

# Generate a local one-time OpenCode pairing URL over Tailscale (never --remote).

DEFAULT_PORT="49374"

die() {
  printf '[pair] ERROR: %s\n' "$*" >&2
  exit 1
}

validate_port() {
  local port="$1"
  if [[ ! "${port}" =~ ^[0-9]+$ ]] || (( port < 1 || port > 65535 )); then
    die "Invalid port '${port}': must be an integer between 1 and 65535."
  fi
}

command -v tailscale >/dev/null 2>&1 || die "tailscale is not installed."
command -v opencode >/dev/null 2>&1 || die "opencode is not installed."

TS_IP="$(tailscale ip -4 2>/dev/null | head -n 1 || true)"
if [[ -z "${TS_IP}" ]]; then
  die "Could not detect Tailscale IPv4 address. Ensure Tailscale is connected."
fi

PORT="${OPENCODE_PORT:-}"
if [[ -z "${PORT}" ]]; then
  PORT="$(opencode service get port 2>/dev/null | tr -dc '0-9' || true)"
fi
PORT="${PORT:-${DEFAULT_PORT}}"
validate_port "${PORT}"

if ! opencode service status >/dev/null 2>&1; then
  die "OpenCode service is not running. Start it with 'opencode service start' or re-run './bootstrap.sh'."
fi

printf '[pair] Generating local pairing URL for http://%s:%s ...\n' "${TS_IP}" "${PORT}"
opencode pair --url "http://${TS_IP}:${PORT}"
