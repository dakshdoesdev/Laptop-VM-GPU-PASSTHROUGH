#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MAIN_SCRIPT="${SCRIPT_DIR}/win11-gpu-vfio.sh"
UWSM_ENV="${HOME}/.config/uwsm/env-hyprland"

red() { printf '\033[1;31m%s\033[0m\n' "$*"; }
yellow() { printf '\033[1;33m%s\033[0m\n' "$*"; }
green() { printf '\033[1;32m%s\033[0m\n' "$*"; }
blue() { printf '\033[1;34m%s\033[0m\n' "$*"; }

info() { blue "[info] $*"; }
warn() { yellow "[warn] $*"; }
err() { red "[err] $*"; }

usage() {
  cat <<USAGE
Usage: $(basename "$0") [status|vfio|hybrid|toggle]

What it does:
  status  Show current UWSM display policy and VM/GPU status.
  vfio    Keep Hyprland AMD-only and ask the main script to prepare NVIDIA for VFIO.
  hybrid  Restore NVIDIA to the host and set UWSM policy to AMD+NVIDIA for future logins.
  toggle  Switch between vfio and hybrid policy.
USAGE
}

current_policy() {
  if grep -q 'export AQ_DRM_DEVICES="${AMD_CARD}"' "$UWSM_ENV" 2>/dev/null; then
    printf 'vfio\n'
    return
  fi

  if grep -q 'export AQ_DRM_DEVICES="${AMD_CARD}:${NVIDIA_CARD}"' "$UWSM_ENV" 2>/dev/null; then
    printf 'hybrid\n'
    return
  fi

  printf 'custom\n'
}

set_policy_vfio() {
  if grep -q 'export AQ_DRM_DEVICES="${AMD_CARD}:${NVIDIA_CARD}"' "$UWSM_ENV" 2>/dev/null; then
    sed -i 's|export AQ_DRM_DEVICES="${AMD_CARD}:${NVIDIA_CARD}"|export AQ_DRM_DEVICES="${AMD_CARD}"|' "$UWSM_ENV"
    info "Updated UWSM policy to AMD-only."
  else
    info "UWSM policy is already AMD-only."
  fi
}

set_policy_hybrid() {
  if grep -q 'export AQ_DRM_DEVICES="${AMD_CARD}"' "$UWSM_ENV" 2>/dev/null; then
    sed -i 's|export AQ_DRM_DEVICES="${AMD_CARD}"|export AQ_DRM_DEVICES="${AMD_CARD}:${NVIDIA_CARD}"|' "$UWSM_ENV"
    info "Updated UWSM policy to AMD+NVIDIA for future logins."
  else
    info "UWSM policy is already AMD+NVIDIA or custom."
  fi
}

show_status() {
  info "UWSM display policy: $(current_policy)"
  "${MAIN_SCRIPT}" status
}

to_vfio() {
  set_policy_vfio
  "${MAIN_SCRIPT}" prepare-gpu "${1:-}"
  warn "If you later want host HDMI on NVIDIA again, switch back to hybrid and log out/in."
}

to_hybrid() {
  set_policy_hybrid
  "${MAIN_SCRIPT}" restore-host
  warn "If you want Hyprland itself to use NVIDIA outputs again, log out and back in after this."
}

main() {
  local cmd="${1:-status}"
  shift || true

  case "$cmd" in
    status)
      show_status
      ;;
    vfio)
      to_vfio "${1:-}"
      ;;
    hybrid)
      to_hybrid
      ;;
    toggle)
      if [[ "$(current_policy)" == "vfio" ]]; then
        to_hybrid
      else
        to_vfio "${1:-}"
      fi
      ;;
    help|-h|--help)
      usage
      ;;
    *)
      err "Unknown command: $cmd"
      usage
      exit 1
      ;;
  esac
}

main "$@"
