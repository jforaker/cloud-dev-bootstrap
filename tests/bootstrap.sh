#!/usr/bin/env bash

# Exercise bootstrap helpers using a throwaway home and stubbed system services.
unset INSTALL_ANTIGRAVITY
# shellcheck source=bootstrap.sh
source "$(dirname "${BASH_SOURCE[0]}")/../bootstrap.sh"

test "${INSTALL_ANTIGRAVITY}" = true

sandbox="$(mktemp -d)"
trap 'rm -rf -- "${sandbox}"' EXIT
HOME="${sandbox}"
export HOME
XDG_CONFIG_HOME="${HOME}/.config"
export XDG_CONFIG_HOME
TS_IP=100.64.0.42
T3_ACTIVE=false
T3_CHANGED=false
T3_FORCE_RESTART=false
T3_CONNECT=false
calls="${sandbox}/calls"
dropin="${XDG_CONFIG_HOME}/systemd/user/t3code.service.d/override.conf"

installed_and_configured=false
t3() {
  case "$1" in
    status)
      if [[ "${installed_and_configured}" == "true" ]]; then
        printf '{"service":{"installed":true,"installedVersion":"%s"},"lan":{"enabled":true},"connect":null}\n' "${T3CODE_VERSION}"
      else
        printf '{"service":{"installed":%s},"lan":{"enabled":false},"connect":null}\n' "${T3_ACTIVE}"
      fi
      ;;
    up)
      [[ "$*" == 'up --lan --no-connect --yes' ]]
      grep -Fxq 'Environment=T3CODE_HOST=100.64.0.42' "${dropin}"
      grep -Fq "Environment=\"PATH=${HOME}/.local/bin:" "${dropin}"
      installed_and_configured=true
      printf '%s\n' "$*" >> "${calls}"
      ;;
    *) die "Unexpected t3 command: $*" ;;
  esac
}

systemctl() {
  printf '%s\n' "$*" >> "${calls}"
  if [[ "$2" == is-enabled ]]; then
    printf 'enabled\n'
  fi
}

loginctl() { printf 'yes\n'; }
ss() { printf 'LISTEN 0 511 %s 0.0.0.0:*\n' "${TS_IP}:${T3_PORT}" "${extra_listener:-${TS_IP}:${T3_PORT}}"; }
curl() {
  case "${*: -1}" in
    *"${T3_HEALTH_PATH}") printf 200 ;;
    *"${T3_AUTH_CHECK_PATH}") printf 401 ;;
    *) return 7 ;;
  esac
}

setup_and_verify_t3
grep -Fxq 'up --lan --no-connect --yes' "${calls}"
: > "${calls}"
T3_ACTIVE=true
installed_and_configured=false
setup_and_verify_t3
if grep -Eq '^(up |--user (start|restart) )' "${calls}"; then
  die "Active T3 service was disturbed"
fi

extra_listener="127.0.0.1:${T3_PORT}"
if (verify_bound_socket "T3 Code" "${TS_IP}" "${T3_PORT}") 2>"${sandbox}/error"; then
  die "Unexpected second listener accepted"
fi
grep -Fq 'listener outside' "${sandbox}/error"

if (run_installer Example https://example.invalid/install touch "${sandbox}/ran") 2>"${sandbox}/error"; then
  die "Failed download accepted"
fi
grep -Fq 'Download failed for https://example.invalid/install' "${sandbox}/error"
test ! -e "${sandbox}/ran"

# Simulate Google's installer to check the staging home and skip-on-rerun.
# The installer calls this stub indirectly.
# shellcheck disable=SC2317
curl() {
  local output
  while [[ "$1" != -o ]]; do shift; done
  output="$2"
  test "${*: -1}" = https://antigravity.google/cli/install.sh
  cat > "${output}" <<'INSTALLER'
set -eu
mkdir -p "${HOME}/.local/bin"
printf '#!/bin/sh\nprintf "1.6.2\\n"\n' > "${HOME}/.local/bin/agy"
chmod +x "${HOME}/.local/bin/agy"
INSTALLER
  printf '%s\n' google-installer >> "${calls}"
}
mkdir -p "${HOME}/.local/bin"
export PATH="${HOME}/.local/bin:/usr/bin:/bin"
install_antigravity
install_antigravity
test "$(agy --version)" = 1.6.2
test "$(grep -Fxc google-installer "${calls}")" = 1

# An existing npm copy must not block the user-level Codex/Claude installs, and
# reruns must not reinstall.
npm_copies="${sandbox}/npm-root"
mkdir -p "${npm_copies}/@openai/codex" "${npm_copies}/@anthropic-ai/claude-code" "${sandbox}/npm-bin"
for cli in codex claude; do
  printf '#!/bin/sh\necho npm-copy\n' > "${sandbox}/npm-bin/${cli}"
  chmod +x "${sandbox}/npm-bin/${cli}"
done
export PATH="${HOME}/.local/bin:${sandbox}/npm-bin:/usr/bin:/bin"
npm() {
  [[ "$*" == 'root -g' ]] || die "Unexpected npm command: $*"
  printf '%s\n' "${npm_copies}"
}
curl() {
  local output cli
  while [[ "$1" != -o ]]; do shift; done
  output="$2"
  case "${*: -1}" in
    https://chatgpt.com/codex/install.sh) cli=codex ;;
    https://claude.ai/install.sh) cli=claude ;;
    *) die "Unexpected download: ${*: -1}" ;;
  esac
  cat > "${output}" <<INSTALLER
set -eu
printf '#!/bin/sh\necho user-copy\n' > "\${HOME}/.local/bin/${cli}"
chmod +x "\${HOME}/.local/bin/${cli}"
INSTALLER
  printf '%s\n' "${cli}-installer" >> "${calls}"
}
for cli in codex claude; do
  "install_${cli}" 2>"${sandbox}/error"
  grep -Fq 'uninstall -g @' "${sandbox}/error"
  "install_${cli}" 2>/dev/null
  test "$("${cli}" --version)" = user-copy
  test "$(grep -Fxc "${cli}-installer" "${calls}")" = 1
done
