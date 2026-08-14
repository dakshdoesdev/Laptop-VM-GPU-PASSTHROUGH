# Windows External-SSD + RTX VFIO

Date checked: 2026-03-23 (Asia/Kolkata)

## What is true on this machine

- External Windows install is on `/dev/disk/by-id/ata-SSD_AAAA0000000000330596` -> `/dev/sda`.
- NVIDIA GPU and NVIDIA HDMI audio are isolated in IOMMU group `13`.
- Internal laptop panel is on AMD (`eDP-1`).
- HDMI is on NVIDIA (`card1-HDMI-A-1`), so that HDMI output belongs to the guest while the GPU VM is running.
- `supergfxctl` is present and reports support for `Integrated`, `Hybrid`, and `Vfio`.

## What was wrong with the old setup

- One script was doing raw PCI driver surgery (`gpu-isolate-now.sh`).
- Another script was mutating libvirt XML on the fly with `sed`.
- The safe-mode VM and the GPU VM were really two different hardware profiles, but they were being treated like one mutable definition.
- That is how you end up with black-screen / cursor-only states, invalid libvirt XML, and inconsistent behavior between Hyprland, supergfxd, and libvirt.

## What changed

- `win11-gpu-vfio.sh` now uses two explicit libvirt profiles:
  - `profiles/Windows11-GPU-pass.xml`
  - `profiles/Windows11-GPU-safe.xml`
- GPU mode switching now prefers `supergfxctl -m Vfio` first.
- Raw manual unbind is no longer the default path. It is only used if you explicitly ask for it with `prepare-gpu --manual`.
- `gpu-isolate-now.sh` is now just a compatibility wrapper around the main script.
- The main script now knows the Omarchy-specific recovery path:
  - `stage-omarchy-vfio` stages an `Integrated` boot plus Omarchy's safety files, then you reboot.
  - `stage-omarchy-hybrid` stages a return to normal `Hybrid` boot, then you reboot.

## Main commands

```bash
cd /home/dux/Work/tries/experiments/windows11-gpu-vfio-2026-03-23
./win11-gpu-vfio.sh status
./win11-gpu-vfio.sh start --lg
./looking-glass-client.sh
./win11-gpu-vfio.sh start --safe
./win11-gpu-vfio.sh stop
./win11-gpu-vfio.sh prepare-gpu
./win11-gpu-vfio.sh start --gpu
./win11-gpu-vfio.sh restore-host
./win11-gpu-vfio.sh stage-omarchy-vfio
./win11-gpu-vfio.sh stage-omarchy-hybrid
sudo ./boot-vfio-setup.sh
sudo ./boot-vfio-revert.sh
sudo ./install-looking-glass-acl-hook.sh
```

## Looking Glass

Use this path if you want the Windows VM on the laptop screen instead of an external HDMI monitor.

What changed for this:

- `start --lg` is now an alias for the passthrough+SPICE fallback profile.
- The VM profiles now mount a small ISO at `/var/tmp/windows11-gpu-vfio-2026-03-23/looking-glass-tools.iso`.
- That ISO is generated locally and contains:
  - `looking-glass-host-setup.exe`
  - `README.txt`
- The Looking Glass host installer is not committed to this repo. Download the B7 host archive from the official Looking Glass release/install docs, place it next to `make-looking-glass-tools-iso.sh` as `LookingGlass-Host-B7.exe`, then run `./make-looking-glass-tools-iso.sh`.
- `looking-glass-client.sh` first checks for an optional local client build at:
  - `lg-client-build/looking-glass/src/looking-glass-B7/client/build-codex/looking-glass-client`
- If no local client exists, it uses `/usr/bin/looking-glass-client`.

One-time host-side setup:

```bash
cd /home/dux/Work/tries/experiments/windows11-gpu-vfio-2026-03-23
sudo ./install-looking-glass-acl-hook.sh
```

This installs a tiny libvirt hook that grants user `dux` read/write access to `/dev/shm/looking-glass` every time the VM starts.

Guest-side setup:

1. Start safe mode first if the guest app is not installed yet:
   - `./win11-gpu-vfio.sh start --safe`
2. Open the VM in `virt-manager`.
3. Inside Windows, open the generated `LGTOOLS` CD and run `looking-glass-host-setup.exe` as Administrator.
4. Reboot the Windows guest after the installer finishes.

Normal Looking Glass flow:

```bash
./win11-gpu-vfio.sh stop
./win11-gpu-vfio.sh start --lg
./looking-glass-client.sh
```

Important:

- Looking Glass lets you see and control Windows on the Linux laptop screen.
- It does not change the physical wiring of the laptop.
- Official Looking Glass docs still require the guest GPU to have a connected display.
- On this Lenovo, that means the passed-through RTX may still need an HDMI sink or dummy plug even if you are viewing the VM through Looking Glass.

## Reboot-Time VFIO

Use this path if the live `supergfxctl -> Vfio` handoff keeps failing.

What it stages:

- a Limine cmdline drop-in for `amd_iommu=on iommu=pt`
- early `vfio` modules in `mkinitcpio`
- a clean `/etc/modprobe.d/vfio.conf` with your RTX GPU and audio IDs
- a `vfio-pci` softdep override
- disables `supergfxd` on future boots so it does not fight the boot-time VFIO bind

Commands:

```bash
cd /home/dux/Work/tries/experiments/windows11-gpu-vfio-2026-03-23
sudo ./boot-vfio-setup.sh
sudo reboot
```

After reboot:

```bash
lspci -nnk -s 01:00.0
lspci -nnk -s 01:00.1
```

Both devices should show:

```text
Kernel driver in use: vfio-pci
```

Only after that should you start the VM:

```bash
./win11-gpu-vfio.sh start --gpu
```

Rollback:

```bash
sudo ./boot-vfio-revert.sh
sudo reboot
```

## Blind Boot Debug

If the VM starts and the passed-through HDMI stays black, use the debug profile:

```bash
./win11-gpu-vfio.sh stop
./win11-gpu-vfio.sh start --gpu-debug
```

Then open the SPICE display with `virt-manager` or `remote-viewer` using the URI printed by the script. That lets you inspect Windows while the RTX is still attached to the guest.

## Recommended flow

1. Boot into your normal AMD-only Hyprland session.
2. Check state:
   - `./win11-gpu-vfio.sh status`
3. If the status still says `supergfx_mode: Hybrid` and `supergfx_pending_mode: Vfio`, do not keep retrying logout.
   - Run `./win11-gpu-vfio.sh stage-omarchy-vfio`
   - Reboot
4. After reboot, log in and check state again:
   - `./win11-gpu-vfio.sh status`
5. If you want the debug/safe VM:
   - `./win11-gpu-vfio.sh start --safe`
6. If you want full passthrough:
   - `./win11-gpu-vfio.sh stop`
   - `./win11-gpu-vfio.sh prepare-gpu`
   - `./win11-gpu-vfio.sh start --gpu`
7. When done:
   - `./win11-gpu-vfio.sh stop`
   - `./win11-gpu-vfio.sh restore-host`
8. If you want normal Linux hybrid mode back on future boots:
   - `./win11-gpu-vfio.sh stage-omarchy-hybrid`
   - Reboot

## About the black screen + cursor problem

- The old manual unbind path is the most likely reason for the TTY black-screen behavior.
- On this laptop, the cleaner path is to let `supergfxctl` move the dGPU to `Vfio` mode and let libvirt start the GPU profile from a known XML file.
- On this Omarchy install, `Hybrid -> Vfio` may not complete through logout alone. The reliable path is:
  - stage `Integrated` boot
  - reboot
  - request `Vfio` from that clean session
- If `prepare-gpu` still fails, the script now stops and shows what still has open NVIDIA handles instead of blindly forcing the device away from the host.

## Online findings that matter here

- `supergfxctl` documents that switching between `Integrated` and `Vfio` is intended to be instant on supported laptops.
- The long-running Optimus laptop dGPU passthrough guide notes that laptop passthrough is model-specific, and external output only works on machines where the physical port is actually wired to the dGPU.
- That same guide also notes that some laptops still need extra VBIOS / ROM work when the guest boots but the external screen stays black.

Your local DRM state already confirms the important part: HDMI on this Lenovo is wired to NVIDIA. So if the guest still boots blind after a clean VFIO handoff, the next suspect is guest-side GPU init or laptop VBIOS behavior, not Hyprland display routing.

## Sources

- Omarchy local NVIDIA config:
  - `/home/dux/.local/share/omarchy/install/config/hardware/nvidia.sh`
- Omarchy local VFIO sleep hook:
  - `/home/dux/.local/share/omarchy/default/systemd/system-sleep/force-igpu`
- supergfxctl manual:
  - https://asus-linux.org/manual/supergfxctl-manual/
- libvirt domain XML format:
  - https://www.libvirt.org/formatdomain.html
- Linux VFIO docs:
  - https://docs.kernel.org/driver-api/vfio.html
- Looking Glass B7 client install:
  - https://looking-glass.io/docs/B7/install_client/
- Looking Glass B7 libvirt install:
  - https://looking-glass.io/docs/B7/install_libvirt/
- Optimus laptop dGPU passthrough guide:
  - https://gist.github.com/Misairu-G/616f7b2756c488148b7309addc940b28
