#!/usr/bin/env bash
set -euo pipefail

# Generate a local one-time pairing URL over Tailscale (never --remote).
# Usage: ./pair.sh [opencode|t3]

export PATH="${HOME}/.local/bin:${PATH}"

DEFAULT_OPENCODE_PORT="49374"
DEFAULT_T3_PORT="3773"

die() {
  printf '[pair] ERROR: %s\n' "$*" >&2
  exit 1
}

usage() {
  printf 'Usage: %s [opencode|t3]\n' "$0"
  printf '  opencode  Generate a local one-time OpenCode pairing URL (default)\n'
  printf '  t3        Generate a Tailscale-rewritten T3 Code pairing URL, app link, and token\n'
}

validate_port() {
  local port="$1"
  if [[ ! "${port}" =~ ^[0-9]+$ ]] || (( port < 1 || port > 65535 )); then
    die "Invalid port '${port}': must be an integer between 1 and 65535."
  fi
}

urlencode() {
  local input="$1"
  local i char encoded=""
  local LC_ALL=C
  for (( i = 0; i < ${#input}; i++ )); do
    char="${input:i:1}"
    case "${char}" in
      [a-zA-Z0-9.~_-]) encoded+="${char}" ;;
      *) printf -v char '%%%02X' "'${char}"; encoded+="${char}" ;;
    esac
  done
  printf '%s' "${encoded}"
}

detect_tailscale_ip() {
  command -v tailscale >/dev/null 2>&1 || die "tailscale is not installed."
  TS_IP="$(tailscale ip -4 2>/dev/null | head -n 1 || true)"
  if [[ -z "${TS_IP}" ]]; then
    die "Could not detect Tailscale IPv4 address. Ensure Tailscale is connected."
  fi
}

pair_opencode() {
  command -v opencode >/dev/null 2>&1 || die "opencode is not installed."
  detect_tailscale_ip

  local port="${OPENCODE_PORT:-}"
  if [[ -z "${port}" ]]; then
    port="$(opencode service get port 2>/dev/null | tr -dc '0-9' || true)"
  fi
  port="${port:-${DEFAULT_OPENCODE_PORT}}"
  validate_port "${port}"

  if ! opencode service status >/dev/null 2>&1; then
    die "OpenCode service is not running. Start it with 'opencode service start' or re-run './bootstrap.sh'."
  fi

  printf '[pair] Generating local pairing URL for http://%s:%s ...\n' "${TS_IP}" "${port}"
  opencode pair --url "http://${TS_IP}:${port}"
}

pair_t3() {
  command -v t3 >/dev/null 2>&1 || die "t3 is not installed."
  detect_tailscale_ip

  local port="${T3_PORT:-}"
  local dropin_dir="${HOME}/.config/systemd/user/t3code.service.d"
  if [[ -z "${port}" && -f "${dropin_dir}/override.conf" ]]; then
    port="$(sed -n 's/^Environment=T3CODE_PORT=//p' "${dropin_dir}/override.conf" 2>/dev/null | tr -dc '0-9' || true)"
  elif [[ -z "${port}" && -f "${dropin_dir}/port.conf" ]]; then
    port="$(sed -n 's/^Environment=T3CODE_PORT=//p' "${dropin_dir}/port.conf" 2>/dev/null | tr -dc '0-9' || true)"
  fi
  port="${port:-${DEFAULT_T3_PORT}}"
  validate_port "${port}"

  local ttl="${T3_PAIR_TTL:-15m}"
  local pair_output=""
  if ! pair_output="$(t3 pair --ttl "${ttl}")"; then
    die "Failed to run 't3 pair --ttl ${ttl}'. Ensure T3 Code is running (check 'systemctl --user status t3code.service' or re-run './bootstrap.sh')."
  fi

  local token=""
  token="$(printf '%s\n' "${pair_output}" | sed -n 's/^Token:[[:space:]]*//p' | head -n 1 | tr -d '[:space:]')"
  if [[ -z "${token}" ]]; then
    die "Could not parse Token from 't3 pair' output."
  fi

  local browser_url="http://${TS_IP}:${port}/pair#token=${token}"
  local encoded_url
  encoded_url="$(urlencode "${browser_url}")"
  local app_url="t3code://pair?pairingUrl=${encoded_url}"

  printf '[pair] T3 Code pairing link (TTL: %s, Tailscale-only):\n' "${ttl}"
  printf 'Browser URL: %s\n' "${browser_url}"
  printf 'App Link:    %s\n' "${app_url}"
  printf 'Token:       %s\n' "${token}"
}

TARGET="${1:-opencode}"
case "${TARGET}" in
  opencode)
    pair_opencode
    ;;
  t3)
    pair_t3
    ;;
  -h|--help)
    usage
    ;;
  *)
    usage >&2
    die "Unknown target '${TARGET}': expected 'opencode' or 't3'."
    ;;
esac
