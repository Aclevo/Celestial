# Crash screen verification

This directory holds the evidence for the Celestial crash screen: QEMU
screenshots, serial logs and the installed-system crash log. All tests ran
without root on the build laptop, with scratch files in `/var/tmp`.

## Build metrics

| Item | Baseline (no feature) | Crash screen build | Difference |
|---|---:|---:|---:|
| ISO file size | 2,113,929,216 bytes | 2,113,929,216 bytes | **0 bytes** |
| `live/filesystem.squashfs` | 1,697,898,496 bytes | 1,698,217,984 bytes | **+319,488 bytes** |
| Installed packages | 2,016 | 2,028 | **+12** |

The ISO file size is the same because xorriso aligns the image to cylinder
blocks. The compressed filesystem grew by 312 KiB; the cylinder padding shrank
by the same amount. The baseline ISO was built from `main` (`f2d23661`) with the
same reference ISO and build script.

Added packages (12):

- `kexec-tools 1:2.0.29-2+b2`
- `makedumpfile 1:1.7.6-1`
- `libxencall1`, `libxendevicemodel1`, `libxenevtchn1`,
  `libxenforeignmemory1`, `libxengnttab1`, `libxenhypfs1`, `libxenmisc4.20`,
  `libxenstore4`, `libxentoolcore1`, `libxentoollog1`
  (`4.20.4+63-g7abfd2bce2-0+deb13u1`, dependencies of `kexec-tools`)

Added files in the image:

| File | Size |
|---|---:|
| `/usr/lib/celestial/crash/crash-screen` | 184,392 bytes |
| `/usr/lib/celestial/crash/logo.ppm` | 98,294 bytes |
| `/usr/local/sbin/celestial-crash-setup` | 7,891 bytes |
| systemd unit, sysctl drop-in, `/etc/celestial/crash-screen.conf` | small text files |

Crash initrd built at boot by `celestial-crash-setup build-initrd`:
**5,428,359 bytes** (about 5.2 MiB). It is written to `/run/celestial-crash/`
and deleted after `kexec -p`.

Reserved RAM: **128 MB** (`134,217,728` bytes in `/sys/kernel/kexec_crash_size`)
on machines with 512 MB to 3 GB of RAM and above 3 GB; no reservation below
512 MB. 96 MB was tried first: it worked on the BIOS path, but the UEFI kexec
crash kernel ran out of memory loading the DRM fallback modules, so the final
flag is `crashkernel=512M-3G:128M,3G-:128M`.

## Tests

### 1. Live BIOS, real panic

Command:

```
scripts/smoke-crash-screen.sh --live
```

QEMU: SeaBIOS, 2048 MB RAM, `-vga std`, live kernel and initrd unpacked from
the built ISO, ISO attached as CD-ROM. The kernel command line carries
`crashkernel=512M-3G:128M,3G-:128M oops=panic panic=30`.

Results:

- `/proc/cmdline` has the crashkernel flag; `/sys/kernel/kexec_crash_size` is
  `134217728`; `/sys/kernel/kexec_crash_loaded` is `1`;
  `celestial-crash-preload.service` is `active`.
- `echo c > /proc/sysrq-trigger` panics the kernel. The crash kernel boots and
  shows the crash screen.
- Stop code: `CELESTIAL_SYSRQ_TRIGGERED_CRASH` (reason `sysrq triggered crash`,
  task `tee`, kernel `6.12.118+deb13-amd64`).
- Space opens the details view with the crashed kernel dmesg tail.
- The countdown reaches zero and the crash kernel calls `reboot(RB_AUTOBOOT)`.
  QEMU runs with `-no-reboot`, so QEMU exiting proves the reboot.
- No installed Celestial disk is attached in this test, so the screen reports
  `Log not saved: no writable Celestial filesystem`.

Evidence: `crash-main-bios.png`, `crash-details-bios.png`,
`crash-serial-bios.log`, `live-pre-bios.log`.

### 2. Live UEFI, real panic

Command:

```
scripts/smoke-crash-screen.sh --uefi
```

QEMU: OVMF (`OVMF_CODE.4m.fd` + `OVMF_VARS.4m.fd`), q35, 2048 MB RAM,
`-vga std`, live kernel and initrd booted through the UEFI stub, ISO attached
as CD-ROM.

Results:

- `FIRMWARE=UEFI`, crashkernel flag present, `kexec_crash_size` is
  `134217728`, `kexec_crash_loaded` is `1`, preload service `active`.
- Panic shows the same crash screen and details view; stop code
  `CELESTIAL_SYSRQ_TRIGGERED_CRASH`.
- Auto-reboot proved by QEMU exiting with `-no-reboot`.
- With 96 MB the UEFI kexec crash kernel panicked with
  `Kernel panic - not syncing: System is deadlocked on memory` in
  `module_decompress` while loading the DRM fallback modules. 128 MB fixes it.

Evidence: `crash-main-uefi.png`, `crash-details-uefi.png`,
`crash-serial-uefi.log`, `live-pre-uefi.log`.

### 3. Installed system, log file and automatic reboot

Commands (the install itself used the final ISO and passed with
`calamares-smoke: OK (all checks passed)`):

```
OMP_THREAD_LIMIT=1 scripts/smoke-calamares-btrfs.sh --stage install \
  -m 1536 -o /var/tmp/crash-scratch/calamares4 \
  iso/celestial-5.0.0-rootless-amd64.iso
scripts/smoke-crash-screen.sh --installed \
  /var/tmp/crash-scratch/calamares4/work/installed.qcow2
```

QEMU: BIOS/SeaBIOS, 2048 MB RAM, `-vga std`, installed btrfs disk as IDE
`/dev/sda` (default GRUB menu, no `-no-reboot`).

Results:

- Installed `/proc/cmdline` has
  `crashkernel=512M-3G:128M,3G-:128M oops=panic panic=30` (from
  `/etc/default/grub.d/99-celestial-crash.cfg`); `kexec_crash_size` is
  `134217728`; `kexec_crash_loaded` is `1`; `celestial-crash-preload.service`
  is `active`.
- `/var/log` is mounted from `/dev/sda1[/@log]`, btrfs, `rw`.
- Panic triggered with `echo c > /proc/sysrq-trigger`. The crash screen shows
  stop code `CELESTIAL_SYSRQ_TRIGGERED_CRASH`, task `sh`, kernel
  `6.12.118+deb13-amd64`, seen in the screenshots and serial log.
- The crash kernel saved the log to
  `/var/log/celestial-crash/crash-20261216-145038.log` (55,234 bytes) and
  called `reboot(RB_AUTOBOOT)`. The machine booted the installed system again
  by itself; the post-reboot uptime was `66.78` s.
- After the automatic reboot the log file contains:

```
Format: 1
Timestamp: 2026-12-16T14:50:38Z
Stop-Code: CELESTIAL_SYSRQ_TRIGGERED_CRASH
Kernel: 6.12.118+deb13-amd64
Task: sh
Panic-Reason: sysrq triggered crash
Hostname: celestial-standardpc
--- dmesg ---
[    0.000000] [      T0] Linux version 6.12.118+deb13-amd64 ...
```

  The dmesg section contains the crashed kernel's command line (including
  `crashkernel=512M-3G:128M,3G-:128M oops=panic panic=30`) and
  `sysrq: Trigger a crash`.

Evidence: `crash-main-installed.png`, `crash-details-installed.png`,
`crash-serial-installed.log`, `installed-pre.log`,
`installed-post-reboot.log`.

### 4. Graphics modes observed in QEMU

| Test | Framebuffer | Resolution |
|---|---|---|
| UEFI direct EFI-stub boot of the crash kernel | `efifb` (built in) | 1280x800x32 |
| BIOS/kexec crash kernel, QEMU `-vga std` | `bochs-drm` (module from crash initrd) | 1280x800x32 |
| UEFI/kexec crash kernel, QEMU `-vga std` | `bochs-drm` (module from crash initrd) | 1280x800x32 |
| BIOS/kexec crash kernel, QEMU `-vga virtio` | `virtio_gpu` (module from crash initrd) | 1280x800x32 |

The stock Debian kernel has `CONFIG_DRM_SIMPLEDRM` disabled. After `kexec`
under UEFI the crash kernel does not inherit the EFI GOP framebuffer, so it
uses the DRM fallback modules; direct EFI-stub boot uses `efifb`. The BIOS
`-vga std` path also uses `bochs-drm` when no VESA framebuffer is set up.

### 5. Keys

- Space toggles the details view (tested in the live BIOS and UEFI runs).
- Enter restarts immediately: tested with the crash initrd in QEMU; QEMU exited
  one second after the key.
- The 30-second countdown auto-reboot was tested in the live BIOS, live UEFI
  and installed runs.

## Risks and limits

- **Real GPUs**: the crash screen needs a linear framebuffer from the firmware
  or one of the DRM modules in the crash initrd (`bochs`, `virtio-gpu`,
  `cirrus`). After UEFI kexec the firmware framebuffer is not inherited in the
  QEMU/OVMF test, so a real GPU without one of those drivers gets the serial
  fallback, not the screen. No GPU firmware is loaded in the crash kernel.
- **Keyboard**: PS/2 is built in; USB keyboards need the USB HID/xHCI/EHCI/OHCI
  modules in the crash initrd. The serial console accepts Space and Enter.
- **`makedumpfile`**: if `/proc/vmcore` or `--dump-dmesg` fails, the log is
  still written with an empty dmesg and stop code `CELESTIAL_KERNEL_PANIC`.
- **kexec under lockdown/Secure Boot**: the preload uses the classic
  `kexec_load` syscall (`kexec -c -p`). A kernel with lockdown may refuse it;
  the machine then keeps the `panic=30` fallback (plain reboot) without the
  crash screen.
- **Crash kernel hang**: if the crash kernel hangs before the screen starts,
  there is no watchdog; `panic=10` only covers a crash kernel panic.
- **Hibernation/Fast Startup**: after a hibernate resume the preload is not
  reloaded, so a panic after resume may not take the crash screen.
- **Reserved RAM** is taken at boot whether or not a panic happens.
- **Log saving**: only btrfs and ext4 roots on SATA/IDE/AHCI/virtio/NVMe are
  supported; encrypted roots, XFS, USB storage and undetected disks leave the
  log unsaved (the screen says so).

## Shared files changed

- `auto/config`: `crashkernel=512M-3G:128M,3G-:128M oops=panic panic=30` in
  `--bootappend-live`.
- `scripts/prepare-calamares.sh`: adds the flags to the live isolinux and GRUB
  entries of the built medium (failsafe omitted) and checks them.
- `config/package-lists/calamares.list.chroot`: adds `kexec-tools` and
  `makedumpfile`.
- `config/includes.chroot/etc/calamares/scripts/celestial-target-setup.sh`:
  writes `/etc/default/grub.d/99-celestial-crash.cfg` with the same flags on
  installed systems.
- `config/includes.chroot/etc/grub.d/41_celestial_snapshots`: snapshot GRUB
  entries carry the same flags.
- `scripts/serial-run.py`: `--step-timeout` is now used by `Console.run`
  instead of the hardcoded 1800 s; the loaded-host Calamares install wait needs
  to exceed 30 minutes.
- `README.md`, `doc/recovery-mode/README.md`: crash-screen mentions.

New files: `config/crash-screen/*`, the crash initrd/setup/unit/config under
`config/includes.chroot/`, `scripts/build-crash-screen.sh`,
`scripts/smoke-crash-screen.sh`, `doc/crash-screen.md` and this directory.

## Reproduce

```
# rebuild the renderer binary (in a debian:13.8 container)
scripts/build-crash-screen.sh

# full ISO build
scripts/build-iso-rootless.sh \
  --reference /home/ob/Projects/Celestial/iso/celestial-5.0.0-rootless-amd64.iso \
  --work /var/tmp/crash-scratch/feature-build

# QEMU tests (scratch in /var/tmp, screenshots in this directory)
scripts/smoke-crash-screen.sh --live
scripts/smoke-crash-screen.sh --uefi
scripts/smoke-crash-screen.sh --installed /path/to/installed.qcow2
```
