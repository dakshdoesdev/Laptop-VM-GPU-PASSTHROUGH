#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${SCRIPT_DIR}/state"

LIMINE_DROPIN="${LIMINE_DROPIN:-/etc/limine-entry-tool.d/vfio-iommu.conf}"
VFIO_MKINITCPIO_CONF="${VFIO_MKINITCPIO_CONF:-/etc/mkinitcpio.conf.d/vfio.conf}"
VFIO_MODPROBE_CONF="${VFIO_MODPROBE_CONF:-/etc/modprobe.d/vfio.conf}"
VFIO_SOFTDEP_CONF="${VFIO_SOFTDEP_CONF:-/etc/modprobe.d/vfio-pci-override.conf}"
SUPERGFX_SERVICE="${SUPERGFX_SERVICE:-supergfxd.service}"
HOST_HDMI_CONF="${HOST_HDMI_CONF:-/etc/modprobe.d/99-hdmi-host-nvidia.conf}"
HOST_HDMI_DISABLED="${HOST_HDMI_DISABLED:-/etc/modprobe.d/99-hdmi-host-nvidia.conf.disabled-by-boot-vfio}"

info() { printf '\033[1;34m[info] %s\033[0m\n' "$*"; }
ok() { printf '\033[1;32m[ok] %s\033[0m\n' "$*"; }

require_root() {
  if [[ $EUID -ne 0 ]]; then
    exec sudo --preserve-env=HOME "$0" "$@"
  fi
}

require_root "$@"

rm -f "$LIMINE_DROPIN" "$VFIO_MKINITCPIO_CONF" "$VFIO_MODPROBE_CONF" "$VFIO_SOFTDEP_CONF"

if [[ -f "$HOST_HDMI_DISABLED" ]]; then
  mv -f "$HOST_HDMI_DISABLED" "$HOST_HDMI_CONF"
fi

systemctl enable "$SUPERGFX_SERVICE" >/dev/null 2>&1 || true

info "Rebuilding Limine/UKI entries."
limine-update

ok "Boot-time VFIO settings were reverted."
printf '\nNext steps:\n'
printf '  1. Reboot.\n'
printf '  2. Linux should return to normal host-driven GPU behavior.\n'
