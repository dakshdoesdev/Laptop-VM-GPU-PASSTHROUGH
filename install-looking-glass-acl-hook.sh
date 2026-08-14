#!/usr/bin/env bash
set -euo pipefail

[[ "${EUID}" -eq 0 ]] || {
  printf '[err] Run as root: sudo %s\n' "$(basename "$0")" >&2
  exit 1
}

USER_NAME="${SUDO_USER:-dux}"
HOOK_DIR="/etc/libvirt/hooks/qemu.d/Windows11-GPU/started/begin"
HOOK_PATH="${HOOK_DIR}/50-looking-glass-acl.sh"
SHM_FILE="/dev/shm/looking-glass"

command -v setfacl >/dev/null 2>&1 || {
  printf '[err] Missing setfacl (acl package)\n' >&2
  exit 1
}

mkdir -p "$HOOK_DIR"

cat > "$HOOK_PATH" <<EOF
#!/usr/bin/env bash
set -euo pipefail

if [[ -e "${SHM_FILE}" ]]; then
  setfacl -m "u:${USER_NAME}:rw" "${SHM_FILE}"
fi
EOF

chmod 0755 "$HOOK_PATH"

if [[ -e "$SHM_FILE" ]]; then
  setfacl -m "u:${USER_NAME}:rw" "$SHM_FILE"
fi

printf '[ok] Installed ACL hook: %s\n' "$HOOK_PATH"
printf '[ok] User with Looking Glass access: %s\n' "$USER_NAME"
