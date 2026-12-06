#!/usr/bin/env bash
set -euo pipefail

# Generate a local one-time OpenCode pairing URL over Tailscale (never --remote).

DEFAULT_PORT="49374"

die() {
  printf '[pair] ERROR: %s\n' "$*" >&2
  exit 1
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

if ! opencode service status >/dev/null 2>&1; then
  die "OpenCode service is not running. Start it with 'opencode service start' or re-run './bootstrap.sh'."
fi

printf '[pair] Generating local pairing URL for http://%s:%s ...\n' "${TS_IP}" "${PORT}"
opencode pair --url "http://${TS_IP}:${PORT}"
