Looking Glass guest-side setup for this VM

Files on this CD:
- looking-glass-host-setup.exe

Inside Windows:
1. Run LookingGlass-Host-B7.exe as Administrator.
   Real filename on this CD: looking-glass-host-setup.exe
2. Accept the IVSHMEM driver install when prompted.
3. Reboot Windows after the installer finishes.
4. Start the VM again with the Linux command:
   ./win11-gpu-vfio.sh start --lg
5. On Linux, launch:
   ./looking-glass-client.sh

Important:
- Looking Glass lets you view and control the Windows VM on the Linux laptop screen.
- This does not change the guest GPU wiring. The official docs still expect a connected display or dummy plug on the passed-through GPU.
