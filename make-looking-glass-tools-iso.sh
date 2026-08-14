#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
STAGE_DIR="/var/tmp/windows11-gpu-vfio-2026-03-23/lg-tools"
ISO_PATH="/var/tmp/windows11-gpu-vfio-2026-03-23/looking-glass-tools.iso"
HOST_ARCHIVE="${SCRIPT_DIR}/LookingGlass-Host-B7.exe"
README_SRC="${SCRIPT_DIR}/looking-glass-tools/README.txt"

command -v xorriso >/dev/null 2>&1 || {
  printf '[err] Missing xorriso\n' >&2
  exit 1
}

[[ -f "$HOST_ARCHIVE" ]] || {
  printf '[err] Missing host archive: %s\n' "$HOST_ARCHIVE" >&2
  printf '[err] Download the Looking Glass B7 host archive and save it as LookingGlass-Host-B7.exe next to this script.\n' >&2
  exit 1
}

[[ -f "$README_SRC" ]] || {
  printf '[err] Missing guest instructions: %s\n' "$README_SRC" >&2
  exit 1
}

mkdir -p "$STAGE_DIR"
rm -f "${STAGE_DIR}/LookingGlass-Host-B7.exe" "${STAGE_DIR}/looking-glass-host-setup.exe" "${STAGE_DIR}/README.txt"
bsdtar -xOf "$HOST_ARCHIVE" looking-glass-host-setup.exe > "${STAGE_DIR}/looking-glass-host-setup.exe"
cp -f "$README_SRC" "${STAGE_DIR}/README.txt"
chmod 0644 "${STAGE_DIR}/looking-glass-host-setup.exe" "${STAGE_DIR}/README.txt"

tmp_iso="${ISO_PATH}.tmp.$$"
trap 'rm -f "$tmp_iso"' EXIT

xorriso -as mkisofs \
  -quiet \
  -V LGTOOLS \
  -o "$tmp_iso" \
  "$STAGE_DIR"

chmod 0644 "$tmp_iso"
mv -f "$tmp_iso" "$ISO_PATH"
printf '%s\n' "$ISO_PATH"
