# Laptop VM GPU Passthrough

<p align="center">
  <img src="assets/hero.png" alt="Laptop VM GPU Passthrough - Windows on the dGPU while Linux stays on the iGPU" width="100%">
</p>

<p align="center">
  <strong>Run a Windows VM on a laptop dGPU while the Linux desktop stays on the iGPU.</strong>
</p>

<p align="center">
  <img alt="Shell" src="https://img.shields.io/badge/scripts-Bash-4EAA25">
  <img alt="Libvirt" src="https://img.shields.io/badge/VM-libvirt%20%2B%20QEMU-6f42c1">
  <img alt="VFIO" src="https://img.shields.io/badge/GPU-VFIO-f59e0b">
  <img alt="Looking Glass" src="https://img.shields.io/badge/display-Looking%20Glass%20%2F%20SPICE-0ea5e9">
</p>

## What It Does

This repo packages a laptop GPU-passthrough workflow for hybrid graphics systems:

- Linux keeps the integrated GPU for the host desktop.
- A Windows 11 VM receives the NVIDIA dGPU through VFIO.
- libvirt profiles keep safe/debug/GPU modes separate.
- Looking Glass or SPICE can be used as a fallback display path.
- Reboot-time VFIO setup and rollback scripts are included for systems where live switching is unreliable.

It is meant as a reproducible starting point, not a universal one-click installer. Laptop VFIO depends on your exact GPU wiring, IOMMU groups, firmware, and display outputs.

## Included

```text
win11-gpu-vfio.sh          main VM control script
profiles/                 libvirt XML profiles for safe, GPU, and debug modes
boot-vfio-setup.sh         stage reboot-time VFIO binding
boot-vfio-revert.sh        remove reboot-time VFIO binding
gpu-passthrough-toggle.sh  status and mode helper
looking-glass-client.sh    launch Looking Glass against the running VM
make-looking-glass-tools-iso.sh
looking-glass-tools/       guest setup note for the generated ISO
```

## Requirements

- Linux with KVM, QEMU, libvirt, and virt-manager or virsh.
- Hybrid graphics laptop with a host iGPU and a passthrough-capable dGPU.
- IOMMU enabled in firmware.
- A Windows VM or physical Windows disk prepared for libvirt use.
- Optional: `supergfxctl` for supported hybrid graphics mode switching.
- Optional: Looking Glass B7 client/host tools.

Useful Arch packages:

```bash
sudo pacman -S qemu-full libvirt virt-manager dnsmasq edk2-ovmf bridge-utils
```

Enable libvirt:

```bash
sudo systemctl enable --now libvirtd
sudo usermod -aG libvirt,kvm "$USER"
```

Log out and back in after changing groups.

## Quick Start

Clone the repo:

```bash
git clone https://github.com/dakshdoesdev/Laptop-VM-GPU-PASSTHROUGH.git
cd Laptop-VM-GPU-PASSTHROUGH
```

Check current state:

```bash
./win11-gpu-vfio.sh status
```

Start the safe VM profile first:

```bash
./win11-gpu-vfio.sh start --safe
```

When the safe profile works, try the passthrough profile:

```bash
./win11-gpu-vfio.sh stop
./win11-gpu-vfio.sh prepare-gpu
./win11-gpu-vfio.sh start --gpu
```

Stop and restore the host:

```bash
./win11-gpu-vfio.sh stop
./win11-gpu-vfio.sh restore-host
```

## Looking Glass

Use this when you want to view the Windows VM on the laptop screen instead of relying only on an external monitor.

Install the ACL hook once:

```bash
sudo ./install-looking-glass-acl-hook.sh
```

Generate the guest tools ISO:

```bash
# Download the Looking Glass B7 host archive from the official project first.
# Save it here as: LookingGlass-Host-B7.exe
./make-looking-glass-tools-iso.sh
```

Start the VM with the Looking Glass/SPICE profile:

```bash
./win11-gpu-vfio.sh stop
./win11-gpu-vfio.sh start --lg
./looking-glass-client.sh
```

The repository does not include `LookingGlass-Host-B7.exe` or built client binaries. Download/build those locally.

## Reboot-Time VFIO

Use this only if live switching cannot move the dGPU to VFIO cleanly.

Stage VFIO boot:

```bash
sudo ./boot-vfio-setup.sh
sudo reboot
```

After reboot, verify both GPU functions are bound to `vfio-pci`:

```bash
lspci -nnk -s 01:00.0
lspci -nnk -s 01:00.1
```

Rollback:

```bash
sudo ./boot-vfio-revert.sh
sudo reboot
```

## Safety Notes

- Review the XML profiles before importing them.
- Update disk paths, PCI addresses, memory, CPU topology, and firmware paths for your machine.
- Do not run the boot-time VFIO setup until you understand how to revert it.
- Keep a second login path available when testing GPU handoff.
- Do not commit VM disks, ISO images, firmware blobs, logs, or Looking Glass binaries.

## Verification

The published repo was checked with:

```bash
bash -n *.sh
xmllint --noout profiles/*.xml
git diff --check
```

## References

- [libvirt domain XML](https://www.libvirt.org/formatdomain.html)
- [Linux VFIO documentation](https://docs.kernel.org/driver-api/vfio.html)
- [Looking Glass B7 client install](https://looking-glass.io/docs/B7/install_client/)
- [Looking Glass B7 libvirt install](https://looking-glass.io/docs/B7/install_libvirt/)
- [supergfxctl manual](https://asus-linux.org/manual/supergfxctl-manual/)
