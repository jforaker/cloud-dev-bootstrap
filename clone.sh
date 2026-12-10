#!/usr/bin/env bash
set -euo pipefail

# Interactive multi-select repository cloner for GitHub (gh) and GitLab (glab).
# Fetches available repositories live from authenticated forge CLIs and clones
# selected repositories into DEV_DIR (default: ~/dev).

export PATH="${HOME}/.local/bin:${PATH}"

DEV_DIR="${DEV_DIR:-${HOME}/dev}"
REPO_LIMIT="${REPO_LIMIT:-100}"

log() {
  printf '[clone] %s\n' "$*"
}

warn() {
  printf '[clone] WARNING: %s\n' "$*" >&2
}

die() {
  printf '[clone] ERROR: %s\n' "$*" >&2
  exit 1
}

usage() {
  printf 'Usage: %s\n' "$0"
  printf 'Interactively pick and clone GitHub/GitLab repositories into DEV_DIR (%s).\n' "${DEV_DIR}"
  printf '\nEnvironment variables:\n'
  printf '  DEV_DIR     Target directory for cloned repositories (default: ~/dev)\n'
  printf '  REPO_LIMIT  Max repositories to fetch per forge (default: 100)\n'
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

if [[ $# -gt 0 ]]; then
  usage >&2
  die "Unexpected argument '$1'."
fi

if [[ ! "${REPO_LIMIT}" =~ ^[0-9]+$ ]] || (( REPO_LIMIT < 1 )); then
  die "Invalid REPO_LIMIT '${REPO_LIMIT}': must be a positive integer."
fi

command -v jq >/dev/null 2>&1 || die "'jq' is required. Run './bootstrap.sh' or install jq."

fetch_github_repos() {
  local raw=""
  if ! raw="$(gh repo list --limit "${REPO_LIMIT}" --json nameWithOwner --jq '.[].nameWithOwner' 2>/dev/null)"; then
    warn "Failed to list GitHub repositories via 'gh repo list'."
    return 0
  fi

  local repo
  while IFS= read -r repo; do
    [[ -n "${repo}" ]] || continue
    printf '[github] %s\n' "${repo}"
  done <<< "${raw}"
}

fetch_gitlab_repos() {
  local json=""
  if ! json="$(glab repo list --member --per-page "${REPO_LIMIT}" --output json 2>/dev/null)"; then
    if ! json="$(glab repo list --per-page "${REPO_LIMIT}" --output json 2>/dev/null)"; then
      json="$(glab api "projects?membership=true&simple=true&order_by=last_activity_at&per_page=${REPO_LIMIT}" 2>/dev/null || true)"
    fi
  fi

  if [[ -z "${json}" ]]; then
    warn "Failed to list GitLab repositories via 'glab'."
    return 0
  fi

  local raw=""
  raw="$(printf '%s' "${json}" | jq -r '.[] | .path_with_namespace // empty' 2>/dev/null || true)"

  local repo
  while IFS= read -r repo; do
    [[ -n "${repo}" ]] || continue
    printf '[gitlab] %s\n' "${repo}"
  done <<< "${raw}"
}

select_with_fallback() {
  local -a items=("$@")
  local total="${#items[@]}"
  local idx

  printf '\nAvailable repositories (%d):\n' "${total}" >&2
  for (( idx = 0; idx < total; idx++ )); do
    printf '  %3d) %s\n' "$(( idx + 1 ))" "${items[idx]}" >&2
  done

  printf '\nEnter numbers to clone (space/comma-separated, ranges like 1-3, '\''all'\'', or empty to cancel): ' >&2
  local reply=""
  if ! IFS= read -r reply; then
    return 0
  fi

  reply="${reply//,/ }"
  if [[ -z "${reply//[[:space:]]/}" ]]; then
    return 0
  fi

  if [[ "${reply}" =~ ^[[:space:]]*(all|ALL|\*)[[:space:]]*$ ]]; then
    printf '%s\n' "${items[@]}"
    return 0
  fi

  local -a chosen_flags=()
  local token start end n
  for token in ${reply}; do
    if [[ "${token}" =~ ^([0-9]+)-([0-9]+)$ ]]; then
      start="${BASH_REMATCH[1]}"
      end="${BASH_REMATCH[2]}"
      if (( start < 1 || end < start || end > total )); then
        warn "Ignoring out-of-range selection '${token}' (valid: 1-${total})."
        continue
      fi
      for (( n = start; n <= end; n++ )); do
        chosen_flags[n]=1
      done
    elif [[ "${token}" =~ ^[0-9]+$ ]]; then
      n="${token}"
      if (( n < 1 || n > total )); then
        warn "Ignoring out-of-range selection '${token}' (valid: 1-${total})."
        continue
      fi
      chosen_flags[n]=1
    else
      warn "Ignoring invalid selection token '${token}'."
    fi
  done

  for (( idx = 1; idx <= total; idx++ )); do
    if [[ "${chosen_flags[idx]:-0}" -eq 1 ]]; then
      printf '%s\n' "${items[idx - 1]}"
    fi
  done
}

main() {
  local gh_authed="false"
  local glab_authed="false"

  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    gh_authed="true"
    log "Detected authenticated GitHub CLI (gh)."
  fi

  if command -v glab >/dev/null 2>&1 && glab auth status >/dev/null 2>&1; then
    glab_authed="true"
    log "Detected authenticated GitLab CLI (glab)."
  fi

  if [[ "${gh_authed}" != "true" && "${glab_authed}" != "true" ]]; then
    die "No authenticated forge CLI found. Run 'gh auth login' and/or 'glab auth login' first."
  fi

  local -a candidates=()
  local line

  if [[ "${gh_authed}" == "true" ]]; then
    log "Fetching up to ${REPO_LIMIT} GitHub repositories..."
    while IFS= read -r line; do
      [[ -n "${line}" ]] && candidates+=("${line}")
    done < <(fetch_github_repos)
  fi

  if [[ "${glab_authed}" == "true" ]]; then
    log "Fetching up to ${REPO_LIMIT} GitLab repositories..."
    while IFS= read -r line; do
      [[ -n "${line}" ]] && candidates+=("${line}")
    done < <(fetch_gitlab_repos)
  fi

  if [[ ${#candidates[@]} -eq 0 ]]; then
    log "No repositories returned from authenticated forge CLI(s)."
    exit 0
  fi

  local -a selected=()
  if command -v fzf >/dev/null 2>&1; then
    local fzf_out=""
    fzf_out="$(printf '%s\n' "${candidates[@]}" | fzf --multi --prompt="Clone into ${DEV_DIR}/ > " --header="TAB to toggle multiple repos, ENTER to clone, ESC to cancel" || true)"
    while IFS= read -r line; do
      [[ -n "${line}" ]] && selected+=("${line}")
    done <<< "${fzf_out}"
  else
    warn "'fzf' not found; falling back to numbered selection prompt."
    while IFS= read -r line; do
      [[ -n "${line}" ]] && selected+=("${line}")
    done < <(select_with_fallback "${candidates[@]}")
  fi

  if [[ ${#selected[@]} -eq 0 ]]; then
    log "No repositories selected."
    exit 0
  fi

  mkdir -p "${DEV_DIR}"

  local entry forge full_repo repo_name target_dir
  local cloned_count=0
  local skipped_count=0

  for entry in "${selected[@]}"; do
    forge=""
    full_repo=""
    case "${entry}" in
      "[github] "*)
        forge="github"
        full_repo="${entry#\[github\] }"
        ;;
      "[gitlab] "*)
        forge="gitlab"
        full_repo="${entry#\[gitlab\] }"
        ;;
      *)
        warn "Skipping unrecognized entry: ${entry}"
        continue
        ;;
    esac

    repo_name="${full_repo##*/}"
    repo_name="${repo_name%.git}"
    if [[ -z "${repo_name}" ]]; then
      warn "Could not determine repository directory name from '${full_repo}'; skipping."
      continue
    fi

    target_dir="${DEV_DIR}/${repo_name}"
    if [[ -e "${target_dir}" ]]; then
      log "Skipping ${full_repo}: target directory already exists (${target_dir})."
      skipped_count=$(( skipped_count + 1 ))
      continue
    fi

    if [[ "${forge}" == "github" ]]; then
      log "Cloning GitHub repo ${full_repo} -> ${target_dir} ..."
      gh repo clone "${full_repo}" "${target_dir}"
      cloned_count=$(( cloned_count + 1 ))
    elif [[ "${forge}" == "gitlab" ]]; then
      log "Cloning GitLab repo ${full_repo} -> ${target_dir} ..."
      glab repo clone "${full_repo}" "${target_dir}"
      cloned_count=$(( cloned_count + 1 ))
    fi
  done

  log "Done (cloned: ${cloned_count}, skipped existing: ${skipped_count}, target: ${DEV_DIR})."
}

main "$@"
