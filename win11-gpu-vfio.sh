#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${SCRIPT_DIR}/state"
BACKUP_DIR="${STATE_DIR}/backups"

VM_NAME="${VM_NAME:-Windows11-GPU}"
LIBVIRT_URI="${LIBVIRT_URI:-qemu:///system}"
GPU_PCI="${GPU_PCI:-0000:01:00.0}"
GPU_AUDIO_PCI="${GPU_AUDIO_PCI:-0000:01:00.1}"
WIN_DISK_BYID="${WIN_DISK_BYID:-/dev/disk/by-id/ata-SSD_AAAA0000000000330596}"
WIN_DISK_FALLBACK="${WIN_DISK_FALLBACK:-/dev/sda}"
GPU_PROFILE_XML="${GPU_PROFILE_XML:-${SCRIPT_DIR}/profiles/Windows11-GPU-pass.xml}"
GPU_DEBUG_PROFILE_XML="${GPU_DEBUG_PROFILE_XML:-${SCRIPT_DIR}/profiles/Windows11-GPU-pass-debug.xml}"
SAFE_PROFILE_XML="${SAFE_PROFILE_XML:-${SCRIPT_DIR}/profiles/Windows11-GPU-safe.xml}"
LG_TOOLS_SCRIPT="${LG_TOOLS_SCRIPT:-${SCRIPT_DIR}/make-looking-glass-tools-iso.sh}"
MOBILE_NVIDIA_ACPI_SCRIPT="${MOBILE_NVIDIA_ACPI_SCRIPT:-${SCRIPT_DIR}/make-mobile-nvidia-acpi.sh}"
HDMI_CONNECTOR="${HDMI_CONNECTOR:-/sys/class/drm/card1-HDMI-A-1/status}"
DRIVER_WAIT_SECS="${DRIVER_WAIT_SECS:-20}"
SUPERGFX_SWITCH_TIMEOUT_SECS="${SUPERGFX_SWITCH_TIMEOUT_SECS:-15}"
SUPERGFX_QUERY_TIMEOUT_SECS="${SUPERGFX_QUERY_TIMEOUT_SECS:-5}"
SUPERGFXD_CONFIG="${SUPERGFXD_CONFIG:-/etc/supergfxd.conf}"
OMARCHY_FORCE_IGPU_SRC="${OMARCHY_FORCE_IGPU_SRC:-${HOME}/.local/share/omarchy/default/systemd/system-sleep/force-igpu}"
OMARCHY_DELAY_START_SRC="${OMARCHY_DELAY_START_SRC:-${HOME}/.local/share/omarchy/default/systemd/system/supergfxd.service.d/delay-start.conf}"
SYSTEM_FORCE_IGPU_PATH="${SYSTEM_FORCE_IGPU_PATH:-/usr/lib/systemd/system-sleep/force-igpu}"
SYSTEM_DELAY_START_PATH="${SYSTEM_DELAY_START_PATH:-/etc/systemd/system/supergfxd.service.d/delay-start.conf}"

red() { printf '\033[1;31m%s\033[0m\n' "$*"; }
yellow() { printf '\033[1;33m%s\033[0m\n' "$*"; }
green() { printf '\033[1;32m%s\033[0m\n' "$*"; }
blue() { printf '\033[1;34m%s\033[0m\n' "$*"; }

info() { blue "[info] $*"; }
warn() { yellow "[warn] $*"; }
err() { red "[err] $*"; }

usage() {
  cat <<USAGE
Usage:
  $(basename "$0") status
  $(basename "$0") start [--gpu|--gpu-debug|--lg|--safe|--no-gpu]
  $(basename "$0") stop [timeout_seconds]
  $(basename "$0") prepare-gpu [--manual]
  $(basename "$0") restore-host
  $(basename "$0") define-gpu
  $(basename "$0") define-safe
  $(basename "$0") stage-omarchy-vfio
  $(basename "$0") stage-omarchy-hybrid

What each mode does:
  --gpu       Define the pure GPU-passthrough profile, move NVIDIA to VFIO, then start.
  --gpu-debug Define the passthrough+SPICE fallback profile for blind-boot diagnosis.
  --lg        Alias for --gpu-debug. This is the right mode for Looking Glass.
  --safe      Define the SPICE/VGA profile, keep NVIDIA on host, then start.
  --no-gpu    Alias for --safe.

Notes:
  - This script assumes Hyprland is already running AMD-only.
  - It prefers supergfxctl for GPU mode switching because that is already active on this laptop.
  - It does not rely on ad-hoc libvirt hook scripts or XML sed surgery.
  - On this Omarchy laptop, a clean passthrough handoff may require:
      Hybrid -> Integrated (stage + reboot) -> Vfio (live) -> start VM
USAGE
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    err "Missing command: $1"
    exit 1
  }
}

resolve_win_disk() {
  if [[ -e "$WIN_DISK_BYID" ]]; then
    printf '%s\n' "$WIN_DISK_BYID"
    return
  fi

  if [[ -b "$WIN_DISK_FALLBACK" ]]; then
    printf '%s\n' "$WIN_DISK_FALLBACK"
    return
  fi

  printf '%s\n' ""
}

vm_exists() {
  virsh -c "$LIBVIRT_URI" dominfo "$VM_NAME" >/dev/null 2>&1
}

vm_state() {
  virsh -c "$LIBVIRT_URI" domstate "$VM_NAME" 2>/dev/null || true
}

vm_is_running() {
  [[ "$(vm_state)" == "running" ]]
}

gpu_driver() {
  local dev="$1"
  if [[ -L "/sys/bus/pci/devices/${dev}/driver" ]]; then
    basename "$(readlink -f "/sys/bus/pci/devices/${dev}/driver")"
  else
    printf 'none\n'
  fi
}

current_runtime_profile() {
  if ! vm_is_running; then
    printf 'stopped\n'
    return
  fi

  if virsh -c "$LIBVIRT_URI" dumpxml "$VM_NAME" 2>/dev/null | rg -q "<hostdev mode='subsystem' type='pci'"; then
    printf 'gpu\n'
    return
  fi

  if virsh -c "$LIBVIRT_URI" dumpxml "$VM_NAME" 2>/dev/null | rg -q "<graphics type='spice'"; then
    printf 'safe\n'
    return
  fi

  printf 'custom\n'
}

current_inactive_profile() {
  if ! vm_exists; then
    printf 'missing\n'
    return
  fi

  if virsh -c "$LIBVIRT_URI" dumpxml --inactive "$VM_NAME" 2>/dev/null | rg -q "<hostdev mode='subsystem' type='pci'"; then
    printf 'gpu\n'
    return
  fi

  if virsh -c "$LIBVIRT_URI" dumpxml --inactive "$VM_NAME" 2>/dev/null | rg -q "<graphics type='spice'"; then
    printf 'safe\n'
    return
  fi

  printf 'custom\n'
}

supergfx_available() {
  command -v supergfxctl >/dev/null 2>&1
}

supergfx_mode() {
  if supergfx_available; then
    timeout "${SUPERGFX_QUERY_TIMEOUT_SECS}"s supergfxctl -g 2>/dev/null || true
  fi
}

supergfx_supported() {
  if supergfx_available; then
    timeout "${SUPERGFX_QUERY_TIMEOUT_SECS}"s supergfxctl -s 2>/dev/null || true
  fi
}

supergfx_pending_action() {
  if supergfx_available; then
    timeout "${SUPERGFX_QUERY_TIMEOUT_SECS}"s supergfxctl -p 2>/dev/null || true
  fi
}

supergfx_pending_mode() {
  if supergfx_available; then
    timeout "${SUPERGFX_QUERY_TIMEOUT_SECS}"s supergfxctl -P 2>/dev/null || true
  fi
}

supergfx_config_mode() {
  if [[ -r "$SUPERGFXD_CONFIG" ]]; then
    awk -F'"' '$2 == "mode" { print $4; exit }' "$SUPERGFXD_CONFIG"
  fi
}

supergfx_config_vfio_enable() {
  if [[ -r "$SUPERGFXD_CONFIG" ]]; then
    awk '
      /"vfio_enable"/ {
        gsub(/[,[:space:]]/, "", $2)
        print $2
        exit
      }
    ' FS=':' "$SUPERGFXD_CONFIG"
  fi
}

omarchy_force_igpu_installed() {
  if [[ -f "$SYSTEM_FORCE_IGPU_PATH" ]]; then
    printf 'yes\n'
  else
    printf 'no\n'
  fi
}

omarchy_delay_start_installed() {
  if [[ -f "$SYSTEM_DELAY_START_PATH" ]]; then
    printf 'yes\n'
  else
    printf 'no\n'
  fi
}

connector_status() {
  if [[ -r "$HDMI_CONNECTOR" ]]; then
    cat "$HDMI_CONNECTOR"
  else
    printf 'unknown\n'
  fi
}

disk_mounted_anywhere() {
  local disk="$1"
  lsblk -nrpo NAME,MOUNTPOINT "$disk" 2>/dev/null | awk '$2 != "" {print}'
}

nvidia_active_processes() {
  if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi pmon -c 1 2>/dev/null | awk 'NR > 2 && $2 ~ /^[0-9]+$/ && $10 != "-" {print $2 " " $10}'
  fi
}

nvidia_open_handles() {
  if ! command -v lsof >/dev/null 2>&1; then
    return 0
  fi

  local nodes=()
  local node
  for node in /dev/nvidia*; do
    [[ -e "$node" ]] || continue
    nodes+=("$node")
  done

  if (( ${#nodes[@]} > 0 )); then
    lsof -t "${nodes[@]}" 2>/dev/null | sort -u | while read -r pid; do
      [[ -n "$pid" ]] || continue
      ps -o pid=,comm= -p "$pid" 2>/dev/null
    done
  fi
}

save_system_file_backup() {
  local src="$1"
  local label="$2"
  mkdir -p "${BACKUP_DIR}/system"
  if [[ -r "$src" ]]; then
    local stamp
    stamp="$(date +%Y%m%d-%H%M%S)"
    cp -a "$src" "${BACKUP_DIR}/system/${label}-${stamp}.bak"
  fi
}

print_stage_vfio_guidance() {
  err "This Omarchy setup is still in Hybrid, so logout is not enough."
  err "Stage an Integrated reboot first:"
  err "  ./$(basename "$0") stage-omarchy-vfio"
  err "  sudo reboot"
  err "After reboot and login:"
  err "  ./$(basename "$0") status"
  err "  ./$(basename "$0") start --gpu"
}

print_reboot_to_finish_guidance() {
  err "Integrated boot has been staged, but this boot is still using Hybrid."
  err "Reboot the laptop, log in again, then run:"
  err "  ./$(basename "$0") status"
  err "  ./$(basename "$0") start --gpu"
}

wait_for_driver() {
  local dev="$1"
  local expected="$2"
  local timeout="${3:-$DRIVER_WAIT_SECS}"
  local elapsed=0

  while (( elapsed < timeout )); do
    if [[ "$(gpu_driver "$dev")" == "$expected" ]]; then
      return 0
    fi
    sleep 1
    elapsed=$((elapsed + 1))
  done

  return 1
}

host_mem_available_kib() {
  awk '/MemAvailable:/ { print $2; exit }' /proc/meminfo 2>/dev/null
}

inactive_domain_memory_kib() {
  if vm_exists; then
    virsh -c "$LIBVIRT_URI" dumpxml --inactive "$VM_NAME" 2>/dev/null | awk -F'[<>]' '/<memory / { print $3; exit }'
  fi
}

preflight_memory() {
  local guest_kib available_kib
  guest_kib="$(inactive_domain_memory_kib || true)"
  available_kib="$(host_mem_available_kib || true)"

  [[ -n "$guest_kib" && -n "$available_kib" ]] || return 0

  if (( guest_kib > available_kib )); then
    err "Guest memory is larger than current host MemAvailable."
    err "  guest: $(( guest_kib / 1024 / 1024 )) GiB"
    err "  host available: $(( available_kib / 1024 / 1024 )) GiB"
    err "Lower the VM memory before starting, or free more RAM on the host."
    exit 1
  fi
}

ensure_vm_stopped() {
  local state
  state="$(vm_state)"
  if [[ "$state" == "running" || "$state" == "in shutdown" ]]; then
    err "VM must be stopped first. Current state: $state"
    exit 1
  fi
}

ensure_templates() {
  [[ -f "$GPU_PROFILE_XML" ]] || {
    err "Missing GPU profile XML: $GPU_PROFILE_XML"
    exit 1
  }

  [[ -f "$GPU_DEBUG_PROFILE_XML" ]] || {
    err "Missing GPU debug profile XML: $GPU_DEBUG_PROFILE_XML"
    exit 1
  }

  [[ -f "$SAFE_PROFILE_XML" ]] || {
    err "Missing safe profile XML: $SAFE_PROFILE_XML"
    exit 1
  }

  [[ -x "$LG_TOOLS_SCRIPT" ]] || {
    err "Missing Looking Glass tools script: $LG_TOOLS_SCRIPT"
    exit 1
  }

  [[ -x "$MOBILE_NVIDIA_ACPI_SCRIPT" ]] || {
    err "Missing mobile NVIDIA ACPI script: $MOBILE_NVIDIA_ACPI_SCRIPT"
    exit 1
  }
}

backup_current_definition() {
  mkdir -p "$BACKUP_DIR"

  if vm_exists; then
    local stamp backup_path
    stamp="$(date +%Y%m%d-%H%M%S)"
    backup_path="${BACKUP_DIR}/${VM_NAME}-${stamp}.xml"
    virsh -c "$LIBVIRT_URI" dumpxml --inactive "$VM_NAME" > "$backup_path"
    info "Backed up inactive VM XML to $backup_path"
  fi
}

define_profile() {
  local profile="$1"
  local xml_path

  case "$profile" in
    gpu)
      xml_path="$GPU_PROFILE_XML"
      ;;
    gpu-debug)
      xml_path="$GPU_DEBUG_PROFILE_XML"
      ;;
    safe)
      xml_path="$SAFE_PROFILE_XML"
      ;;
    *)
      err "Unknown profile: $profile"
      exit 1
      ;;
  esac

  ensure_vm_stopped
  ensure_templates
  "$MOBILE_NVIDIA_ACPI_SCRIPT" >/dev/null
  backup_current_definition
  virsh -c "$LIBVIRT_URI" define "$xml_path" >/dev/null
  green "Defined ${VM_NAME} with the ${profile} profile."
}

ensure_lg_tools_iso() {
  "$LG_TOOLS_SCRIPT" >/dev/null
}

manual_bind_vfio() {
  info "Falling back to manual VFIO bind."
  sudo systemctl stop nvidia-persistenced 2>/dev/null || true
  sudo systemctl stop nvidia-powerd 2>/dev/null || true
  sudo modprobe vfio-pci
  sudo modprobe -r nvidia_drm 2>/dev/null || true
  sudo modprobe -r nvidia_modeset 2>/dev/null || true
  sudo modprobe -r nvidia_uvm 2>/dev/null || true
  sudo modprobe -r nvidia 2>/dev/null || true

  if [[ -e "/sys/bus/pci/devices/${GPU_PCI}/driver/unbind" ]]; then
    printf '%s\n' "$GPU_PCI" | sudo tee "/sys/bus/pci/devices/${GPU_PCI}/driver/unbind" >/dev/null
  fi

  if [[ -e "/sys/bus/pci/devices/${GPU_AUDIO_PCI}/driver/unbind" ]]; then
    printf '%s\n' "$GPU_AUDIO_PCI" | sudo tee "/sys/bus/pci/devices/${GPU_AUDIO_PCI}/driver/unbind" >/dev/null
  fi

  printf 'vfio-pci\n' | sudo tee "/sys/bus/pci/devices/${GPU_PCI}/driver_override" >/dev/null
  printf 'vfio-pci\n' | sudo tee "/sys/bus/pci/devices/${GPU_AUDIO_PCI}/driver_override" >/dev/null

  printf '%s\n' "$GPU_PCI" | sudo tee /sys/bus/pci/drivers/vfio-pci/bind >/dev/null
  printf '%s\n' "$GPU_AUDIO_PCI" | sudo tee /sys/bus/pci/drivers/vfio-pci/bind >/dev/null
}

bind_driverless_devices_to_vfio() {
  info "Binding already-detached NVIDIA devices directly to vfio-pci."
  sudo modprobe vfio-pci

  printf 'vfio-pci\n' | sudo tee "/sys/bus/pci/devices/${GPU_PCI}/driver_override" >/dev/null
  printf 'vfio-pci\n' | sudo tee "/sys/bus/pci/devices/${GPU_AUDIO_PCI}/driver_override" >/dev/null

  printf '%s\n' "$GPU_PCI" | sudo tee /sys/bus/pci/drivers_probe >/dev/null
  printf '%s\n' "$GPU_AUDIO_PCI" | sudo tee /sys/bus/pci/drivers_probe >/dev/null

  if [[ "$(gpu_driver "$GPU_PCI")" != "vfio-pci" && -e /sys/bus/pci/drivers/vfio-pci/bind ]]; then
    printf '%s\n' "$GPU_PCI" | sudo tee /sys/bus/pci/drivers/vfio-pci/bind >/dev/null || true
  fi
  if [[ "$(gpu_driver "$GPU_AUDIO_PCI")" != "vfio-pci" && -e /sys/bus/pci/drivers/vfio-pci/bind ]]; then
    printf '%s\n' "$GPU_AUDIO_PCI" | sudo tee /sys/bus/pci/drivers/vfio-pci/bind >/dev/null || true
  fi
}

stage_omarchy_vfio() {
  ensure_vm_stopped

  [[ -f "$OMARCHY_FORCE_IGPU_SRC" ]] || {
    err "Missing Omarchy source file: $OMARCHY_FORCE_IGPU_SRC"
    exit 1
  }

  [[ -f "$OMARCHY_DELAY_START_SRC" ]] || {
    err "Missing Omarchy source file: $OMARCHY_DELAY_START_SRC"
    exit 1
  }

  [[ -f "$SUPERGFXD_CONFIG" ]] || {
    err "Missing supergfxd config: $SUPERGFXD_CONFIG"
    exit 1
  }

  save_system_file_backup "$SUPERGFXD_CONFIG" "supergfxd.conf"
  save_system_file_backup "$SYSTEM_FORCE_IGPU_PATH" "force-igpu"
  save_system_file_backup "$SYSTEM_DELAY_START_PATH" "delay-start.conf"

  info "Staging Omarchy Integrated boot path so Vfio can be requested cleanly after reboot."
  sudo sed -i 's/"mode": ".*"/"mode": "Integrated"/' "$SUPERGFXD_CONFIG"
  sudo sed -i 's/"vfio_enable": false/"vfio_enable": true/' "$SUPERGFXD_CONFIG"
  sudo install -Dm755 "$OMARCHY_FORCE_IGPU_SRC" "$SYSTEM_FORCE_IGPU_PATH"
  sudo install -Dm644 "$OMARCHY_DELAY_START_SRC" "$SYSTEM_DELAY_START_PATH"
  sudo systemctl enable supergfxd >/dev/null 2>&1 || true
  sudo systemctl daemon-reload

  green "Integrated boot has been staged."
  warn "Next step: reboot, log in, then run:"
  printf '  ./%s status\n' "$(basename "$0")"
  printf '  ./%s start --gpu\n' "$(basename "$0")"
}

stage_omarchy_hybrid() {
  ensure_vm_stopped

  [[ -f "$SUPERGFXD_CONFIG" ]] || {
    err "Missing supergfxd config: $SUPERGFXD_CONFIG"
    exit 1
  }

  save_system_file_backup "$SUPERGFXD_CONFIG" "supergfxd.conf"
  save_system_file_backup "$SYSTEM_FORCE_IGPU_PATH" "force-igpu"
  save_system_file_backup "$SYSTEM_DELAY_START_PATH" "delay-start.conf"

  info "Restoring Omarchy Hybrid boot policy."
  sudo sed -i 's/"mode": ".*"/"mode": "Hybrid"/' "$SUPERGFXD_CONFIG"
  sudo rm -f "$SYSTEM_FORCE_IGPU_PATH"
  sudo rm -f "$SYSTEM_DELAY_START_PATH"
  sudo systemctl daemon-reload

  green "Hybrid boot has been staged."
  warn "Next step: reboot if you want the host to use the NVIDIA GPU normally again."
}

prepare_gpu() {
  local manual_fallback=0
  if [[ "${1:-}" == "--manual" ]]; then
    manual_fallback=1
  fi

  ensure_vm_stopped

  local disk active handles
  disk="$(resolve_win_disk)"
  [[ -n "$disk" ]] || {
    err "Windows disk not found."
    exit 1
  }

  if [[ "$(gpu_driver "$GPU_PCI")" == "vfio-pci" && "$(gpu_driver "$GPU_AUDIO_PCI")" == "vfio-pci" ]]; then
    green "GPU is already isolated for VFIO."
    return 0
  fi

  local config_mode
  config_mode="$(supergfx_config_mode || true)"

  if [[ "$manual_fallback" -ne 1 && "$config_mode" == "Integrated" && "$(gpu_driver "$GPU_PCI")" == "none" && "$(gpu_driver "$GPU_AUDIO_PCI")" == "none" ]]; then
    bind_driverless_devices_to_vfio
    if wait_for_driver "$GPU_PCI" vfio-pci && wait_for_driver "$GPU_AUDIO_PCI" vfio-pci; then
      green "Detached NVIDIA devices are now bound to vfio-pci."
      return 0
    fi
    warn "Direct vfio-pci bind from Integrated mode did not complete in time."
  fi

  local pending_action pending_mode current_mode
  pending_action="$(supergfx_pending_action || true)"
  pending_mode="$(supergfx_pending_mode || true)"
  current_mode="$(supergfx_mode || true)"

  if [[ "$manual_fallback" -ne 1 && "$config_mode" == "Integrated" && "$current_mode" == "Hybrid" ]]; then
    print_reboot_to_finish_guidance
    exit 1
  fi

  if [[ "$manual_fallback" -ne 1 && "$pending_action" == "Logout required to complete mode change" && "$pending_mode" == "Vfio" ]]; then
    print_stage_vfio_guidance
    exit 1
  fi

  if supergfx_available && printf '%s\n' "$(supergfx_supported)" | rg -q "Vfio"; then
    info "Requesting supergfxctl Vfio mode."
    local switch_out=""
    local switch_rc=0
    switch_out="$(timeout "${SUPERGFX_SWITCH_TIMEOUT_SECS}"s supergfxctl -m Vfio 2>&1)" || switch_rc=$?
    if (( switch_rc == 0 )); then
      pending_action="$(supergfx_pending_action || true)"
      pending_mode="$(supergfx_pending_mode || true)"
      if [[ "$pending_action" == "Logout required to complete mode change" && "$pending_mode" == "Vfio" ]]; then
        print_stage_vfio_guidance
        exit 1
      fi
      if wait_for_driver "$GPU_PCI" vfio-pci && wait_for_driver "$GPU_AUDIO_PCI" vfio-pci; then
        green "supergfxctl moved the NVIDIA dGPU to VFIO."
        return 0
      fi
      warn "supergfxctl returned, but the GPU did not reach vfio-pci in time."
    else
      if [[ -n "$switch_out" ]]; then
        warn "$switch_out"
      fi
      if (( switch_rc == 124 )); then
        warn "supergfxctl timed out after ${SUPERGFX_SWITCH_TIMEOUT_SECS}s."
      fi
      if printf '%s\n' "$switch_out" | rg -q "change to Integrated before you can change to Vfio"; then
        print_stage_vfio_guidance
        exit 1
      fi
      if [[ "$(gpu_driver "$GPU_PCI")" == "none" && "$(gpu_driver "$GPU_AUDIO_PCI")" == "none" ]]; then
        bind_driverless_devices_to_vfio
        if wait_for_driver "$GPU_PCI" vfio-pci && wait_for_driver "$GPU_AUDIO_PCI" vfio-pci; then
          green "Bound detached NVIDIA devices to vfio-pci after supergfxctl fallback."
          return 0
        fi
      fi
      pending_action="$(supergfx_pending_action || true)"
      pending_mode="$(supergfx_pending_mode || true)"
      if [[ "$pending_action" == "Logout required to complete mode change" && "$pending_mode" == "Vfio" ]]; then
        print_stage_vfio_guidance
        exit 1
      fi
      warn "supergfxctl failed to switch to Vfio. Trying manual fallback."
    fi
  fi

  active="$(nvidia_active_processes || true)"
  handles="$(nvidia_open_handles || true)"

  if [[ "$manual_fallback" -ne 1 ]]; then
    err "The clean supergfxctl path did not finish the switch."
    if [[ -n "$active" ]]; then
      err "Active NVIDIA clients:"
      printf '%s\n' "$active"
    fi
    if [[ -n "$handles" ]]; then
      warn "Open NVIDIA handles still exist. This often means the current graphical session has not fully let go of the dGPU:"
      printf '%s\n' "$handles"
    fi
    err "If you want the old raw unbind path anyway, rerun: $(basename "$0") prepare-gpu --manual"
    exit 1
  fi

  manual_bind_vfio

  if wait_for_driver "$GPU_PCI" vfio-pci && wait_for_driver "$GPU_AUDIO_PCI" vfio-pci; then
    green "Manual VFIO bind completed."
    return 0
  fi

  err "Failed to isolate the NVIDIA GPU for VFIO."
  exit 1
}

manual_restore_host() {
  info "Falling back to manual host rebind."

  if [[ "$(gpu_driver "$GPU_PCI")" == "vfio-pci" ]]; then
    printf '%s\n' "$GPU_PCI" | sudo tee /sys/bus/pci/drivers/vfio-pci/unbind >/dev/null || true
  fi

  if [[ "$(gpu_driver "$GPU_AUDIO_PCI")" == "vfio-pci" ]]; then
    printf '%s\n' "$GPU_AUDIO_PCI" | sudo tee /sys/bus/pci/drivers/vfio-pci/unbind >/dev/null || true
  fi

  printf '\n' | sudo tee "/sys/bus/pci/devices/${GPU_PCI}/driver_override" >/dev/null
  printf '\n' | sudo tee "/sys/bus/pci/devices/${GPU_AUDIO_PCI}/driver_override" >/dev/null
  printf '%s\n' "$GPU_PCI" | sudo tee /sys/bus/pci/drivers_probe >/dev/null
  printf '%s\n' "$GPU_AUDIO_PCI" | sudo tee /sys/bus/pci/drivers_probe >/dev/null
  sudo modprobe nvidia 2>/dev/null || true
  sudo modprobe nvidia_modeset 2>/dev/null || true
  sudo modprobe nvidia_uvm 2>/dev/null || true
  sudo modprobe nvidia_drm 2>/dev/null || true
}

restore_host() {
  ensure_vm_stopped

  if [[ "$(gpu_driver "$GPU_PCI")" == "nvidia" && "$(gpu_driver "$GPU_AUDIO_PCI")" == "snd_hda_intel" ]]; then
    green "GPU is already restored to the host."
    if [[ "$(supergfx_config_mode || true)" == "Integrated" ]]; then
      warn "Boot policy is still Integrated. Run ./$(basename "$0") stage-omarchy-hybrid and reboot if you want normal Hybrid mode back."
    fi
    return 0
  fi

  if supergfx_available && printf '%s\n' "$(supergfx_supported)" | rg -q "Hybrid"; then
    info "Requesting supergfxctl Hybrid mode."
    if supergfxctl -m Hybrid; then
      if wait_for_driver "$GPU_PCI" nvidia && wait_for_driver "$GPU_AUDIO_PCI" snd_hda_intel; then
        green "supergfxctl restored the NVIDIA dGPU to the host."
        return 0
      fi
      warn "supergfxctl returned, but the host drivers did not reattach in time."
    else
      warn "supergfxctl failed to switch back to Hybrid. Trying manual fallback."
    fi
  fi

  manual_restore_host

  if wait_for_driver "$GPU_PCI" nvidia && wait_for_driver "$GPU_AUDIO_PCI" snd_hda_intel; then
    green "Manual host restore completed."
    if [[ "$(supergfx_config_mode || true)" == "Integrated" ]]; then
      warn "Boot policy is still Integrated. Run ./$(basename "$0") stage-omarchy-hybrid and reboot if you want normal Hybrid mode back."
    fi
    return 0
  fi

  err "Failed to restore the NVIDIA GPU to the host."
  exit 1
}

start_vm() {
  local mode="${1:-gpu}"

  case "$mode" in
    --gpu|gpu)
      mode="gpu"
      ;;
    --gpu-debug|gpu-debug)
      mode="gpu-debug"
      ;;
    --lg|lg|--looking-glass|looking-glass)
      mode="gpu-debug"
      ;;
    --safe|safe|--no-gpu)
      mode="safe"
      ;;
    *)
      err "Unknown start mode: $mode"
      exit 1
      ;;
  esac

  ensure_vm_stopped

  if [[ "$mode" == "gpu" || "$mode" == "gpu-debug" ]]; then
    if [[ "$mode" == "gpu-debug" ]]; then
      ensure_lg_tools_iso
    fi
    prepare_gpu
    define_profile "$mode"
    preflight_memory
    if [[ "$(connector_status)" != "connected" ]]; then
      warn "NVIDIA HDMI is not detected as connected."
      if [[ "$mode" == "gpu-debug" ]]; then
        warn "Official Looking Glass docs still require a connected display or dummy plug on the guest GPU."
      else
        warn "The guest may still boot, but you will not get an external picture."
      fi
    fi
  else
    ensure_lg_tools_iso
    define_profile safe
    preflight_memory
    if [[ "$(gpu_driver "$GPU_PCI")" == "vfio-pci" || "$(gpu_driver "$GPU_AUDIO_PCI")" == "vfio-pci" ]]; then
      warn "Safe mode does not need the RTX on the host. Leaving the NVIDIA devices on their current driver."
    fi
  fi

  info "Starting ${VM_NAME} with the ${mode} profile."
  virsh -c "$LIBVIRT_URI" start "$VM_NAME"
  sleep 1
  info "VM state: $(vm_state)"

  if [[ "$mode" == "gpu" ]]; then
    warn "The RTX HDMI output belongs to the guest while the VM is running."
  elif [[ "$mode" == "gpu-debug" ]]; then
    warn "The RTX HDMI output belongs to the guest while the VM is running."
    local display_uri
    display_uri="$(virsh -c "$LIBVIRT_URI" domdisplay "$VM_NAME" 2>/dev/null || true)"
    if [[ -n "$display_uri" ]]; then
      info "SPICE URI: ${display_uri}"
    fi
    warn "Use ./looking-glass-client.sh after the Windows host app is installed. SPICE stays available as the fallback console."
  else
    warn "Safe mode uses SPICE/VGA. Connect with virt-manager or your SPICE client."
  fi
}

stop_vm() {
  local timeout="${1:-120}"
  local state
  state="$(vm_state)"

  if [[ "$state" != "running" && "$state" != "in shutdown" ]]; then
    info "VM is not running. Current state: ${state:-unknown}"
    return 0
  fi

  info "Sending ACPI shutdown to ${VM_NAME}."
  virsh -c "$LIBVIRT_URI" shutdown "$VM_NAME" >/dev/null || true

  local elapsed=0
  while (( elapsed < timeout )); do
    state="$(vm_state)"
    if [[ "$state" == "shut off" ]]; then
      green "VM stopped cleanly."
      return 0
    fi
    sleep 2
    elapsed=$((elapsed + 2))
  done

  warn "Timed out after ${timeout}s. Forcing power off."
  virsh -c "$LIBVIRT_URI" destroy "$VM_NAME" >/dev/null
  info "VM state: $(vm_state)"
}

show_status() {
  local disk
  disk="$(resolve_win_disk)"

  printf 'vm_state: %s\n' "$(vm_state)"
  printf 'runtime_profile: %s\n' "$(current_runtime_profile)"
  printf 'inactive_profile: %s\n' "$(current_inactive_profile)"
  printf 'win_disk_detected: %s\n' "${disk:-missing}"
  if [[ -n "$disk" ]]; then
    printf 'win_disk_real: %s\n' "$(readlink -f "$disk")"
    printf 'win_disk_mounts:\n'
    disk_mounted_anywhere "$(readlink -f "$disk")" || true
  fi
  printf 'gpu_driver(%s): %s\n' "$GPU_PCI" "$(gpu_driver "$GPU_PCI")"
  printf 'gpu_driver(%s): %s\n' "$GPU_AUDIO_PCI" "$(gpu_driver "$GPU_AUDIO_PCI")"
  printf 'nvidia_hdmi_status: %s\n' "$(connector_status)"
  if supergfx_available; then
    printf 'supergfx_mode: %s\n' "$(supergfx_mode)"
    printf 'supergfx_supported: %s\n' "$(supergfx_supported)"
    printf 'supergfx_pending_action: %s\n' "$(supergfx_pending_action)"
    printf 'supergfx_pending_mode: %s\n' "$(supergfx_pending_mode)"
  fi
  printf 'supergfx_config_mode: %s\n' "$(supergfx_config_mode)"
  printf 'supergfx_config_vfio_enable: %s\n' "$(supergfx_config_vfio_enable)"
  printf 'omarchy_force_igpu_hook: %s\n' "$(omarchy_force_igpu_installed)"
  printf 'omarchy_delay_start_override: %s\n' "$(omarchy_delay_start_installed)"

  local active handles
  active="$(nvidia_active_processes || true)"
  handles="$(nvidia_open_handles || true)"
  printf 'nvidia_active_clients:\n'
  if [[ -n "$active" ]]; then
    printf '%s\n' "$active"
  else
    printf '  none\n'
  fi
  printf 'nvidia_open_handles:\n'
  if [[ -n "$handles" ]]; then
    printf '%s\n' "$handles"
  else
    printf '  none\n'
  fi
}

main() {
  local cmd="${1:-status}"
  shift || true

  need_cmd virsh
  need_cmd rg
  need_cmd lspci
  need_cmd lsblk

  case "$cmd" in
    status)
      show_status
      ;;
    start)
      start_vm "${1:-gpu}"
      ;;
    stop)
      stop_vm "${1:-120}"
      ;;
    prepare-gpu|bind)
      prepare_gpu "${1:-}"
      ;;
    restore-host|unbind)
      restore_host
      ;;
    define-gpu)
      define_profile gpu
      ;;
    define-safe)
      define_profile safe
      ;;
    stage-omarchy-vfio)
      stage_omarchy_vfio
      ;;
    stage-omarchy-hybrid)
      stage_omarchy_hybrid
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
