#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
VM_NAME="${VM_NAME:-Windows11-GPU}"
LIBVIRT_URI="${LIBVIRT_URI:-qemu:///system}"
SHM_FILE="${SHM_FILE:-/dev/shm/looking-glass}"
LOCAL_CLIENT="${SCRIPT_DIR}/lg-client-build/looking-glass/src/looking-glass-B7/client/build-codex/looking-glass-client"
SYSTEM_CLIENT="${SYSTEM_CLIENT:-/usr/bin/looking-glass-client}"

err() { printf '\033[1;31m[err] %s\033[0m\n' "$*" >&2; }
warn() { printf '\033[1;33m[warn] %s\033[0m\n' "$*"; }
info() { printf '\033[1;34m[info] %s\033[0m\n' "$*"; }

pick_client() {
  if [[ -x "$LOCAL_CLIENT" ]]; then
    printf '%s\n' "$LOCAL_CLIENT"
    return
  fi

  if [[ -x "$SYSTEM_CLIENT" ]] && ! ldd "$SYSTEM_CLIENT" 2>/dev/null | rg -q 'not found'; then
    printf '%s\n' "$SYSTEM_CLIENT"
    return
  fi

  printf '%s\n' ""
}

vm_running() {
  [[ "$(virsh -c "$LIBVIRT_URI" domstate "$VM_NAME" 2>/dev/null || true)" == "running" ]]
}

parse_spice_uri() {
  local uri
  uri="$(virsh -c "$LIBVIRT_URI" domdisplay "$VM_NAME" 2>/dev/null || true)"
  [[ "$uri" =~ ^spice://([^:]+):([0-9]+)$ ]] || return 1
  printf '%s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

CLIENT_BIN="$(pick_client)"
[[ -n "$CLIENT_BIN" ]] || {
  err "No working Looking Glass client binary found."
  err "Expected local build at ${LOCAL_CLIENT} or a valid system client."
  exit 1
}

vm_running || {
  err "${VM_NAME} is not running."
  err "Start it with: ./win11-gpu-vfio.sh start --lg"
  exit 1
}

[[ -e "$SHM_FILE" ]] || {
  err "Missing shared memory file: ${SHM_FILE}"
  err "The VM must be running in Looking Glass mode first."
  exit 1
}

if [[ ! -r "$SHM_FILE" || ! -w "$SHM_FILE" ]]; then
  err "No read/write access to ${SHM_FILE}"
  err "Install the ACL hook once with:"
  err "  sudo ./install-looking-glass-acl-hook.sh"
  exit 1
fi

read -r spice_host spice_port < <(parse_spice_uri) || {
  err "Failed to read the SPICE URI from libvirt."
  exit 1
}

info "Using client: ${CLIENT_BIN}"
info "Using SPICE: ${spice_host}:${spice_port}"
exec "$CLIENT_BIN" \
  -F \
  -a \
  -f "$SHM_FILE" \
  -c "$spice_host" \
  -p "$spice_port" \
  "$@"
