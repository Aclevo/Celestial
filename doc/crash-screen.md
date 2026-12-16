# Celestial crash screen

When the Celestial kernel panics, the machine shows a full-screen Celestial
crash screen instead of a text panic or a frozen screen. The screen shows a sad
face, the Celestial logo, a stop code derived from the panic, a QR code with the
crash details, a countdown with a progress bar, keys to show the panic log and
the **Restart options** page, and a key to restart now. It saves the panic log
on a best-effort basis and reboots by itself after about 30 seconds.

The mechanism is the kexec crash kernel path. No Debian kernel patch is used:
the stock trixie kernel `6.12.118+deb13-amd64` carries the whole feature.

## Mechanism

### Kernel command line

Every normal live boot entry (Live, Live French, Install Celestial, Celestial
Recovery) and the installed system's GRUB entry carry:

```
crashkernel=512M-3G:128M,3G-:128M oops=panic panic=30
```

| Flag | What it does |
|---|---|
| `crashkernel=` | Reserves the crash kernel memory at boot. The kernel range syntax gives **128 MB** on machines with 512 MB to 3 GB of RAM (this includes 2 GB machines) and **128 MB** above 3 GB. Below 512 MB there is no crash kernel reservation and no crash screen. |
| `oops=panic` | Makes a kernel oops panic, so an oops takes the crash screen instead of leaving the machine half alive. |
| `panic=30` | Fallback when the crash kernel is not loaded: the kernel reboots after 30 s instead of hanging. |

The live entries get these flags from `scripts/prepare-calamares.sh` (rootless
build) and `auto/config` `--bootappend-live` (root build template). The
installed system gets them from `/etc/default/grub.d/99-celestial-crash.cfg`,
written by `celestial-target-setup.sh` during install. The read-only snapshot
GRUB entries also carry them (`41_celestial_snapshots`). The failsafe live
entry is left without the reservation.

At run time `/etc/sysctl.d/90-celestial-crash.conf` also sets
`kernel.panic_on_oops = 1` and `kernel.panic = 30`, so an oops after boot is a
panic too.

The reservation is a fixed RAM cost for the whole uptime of the machine:
**128 MB** on machines with 512 MB to 3 GB of RAM (6.25 % of 2048 MB), **128 MB**
above 3 GB. 96 MB was tried first and worked on BIOS/SeaBIOS, but on UEFI the
crash kernel ran out of memory loading the DRM fallback modules, so 128 MB is
the smallest size that works on both paths in QEMU. The crash kernel and its
initrd live inside that reservation. To turn the
feature off, add `celestial.crashkernel=0` to the kernel command line or set
`ENABLED=no` in `/etc/celestial/crash-screen.conf`; removing `crashkernel=`
from the command line frees the RAM.

### Preload at boot

`celestial-crash-preload.service` is enabled in `multi-user.target` (a symlink
in `config/includes.chroot/etc/systemd/system/multi-user.target.wants/`). It
runs `/usr/local/sbin/celestial-crash-setup preload` once per boot, after
`local-fs.target` and before the display manager.

The script:

1. Checks that `crashkernel=` reserved memory (`/sys/kernel/kexec_crash_size`
   is greater than 0) and that the feature is enabled.
2. Builds the dedicated crash initrd in `/run/celestial-crash/initrd.img` (a
   tmpfs file, deleted again after the load, so it costs RAM only for a moment).
3. Loads the running kernel image `/boot/vmlinuz-$(uname -r)` with that initrd
   using `kexec -p`:
   `rdinit=/init console=ttyS0,115200 quiet loglevel=3 nr_cpus=1 reset_devices
   irqpoll panic=10 celestial.crash=1 celestial.crash_timeout=30
   celestial.hostname=<hostname>`.
4. Asserts `/sys/kernel/kexec_crash_loaded` is `1`.

The crash kernel is the stock trixie kernel. `panic=10` in the crash kernel
makes the machine reboot if the crash screen itself panics.

`/etc/celestial/crash-screen.conf` holds `ENABLED=yes` and `TIMEOUT=30`.

### Crash initrd

The initrd is built at boot from files that are already in the image, so the
ISO does not carry a second initrd. It contains:

| Path | Content |
|---|---|
| `/init` | The crash screen renderer, a C program (`config/crash-screen/crash-screen.c`). It is static UI code with embedded bitmap fonts and logo, linked only against libc and libqrencode. |
| `/usr/lib/celestial/crash/logo.ppm` | Celestial logo in light ice blue and yellow, composited on the screen's blue. |
| `/usr/bin/makedumpfile` | Extracts the crashed kernel's dmesg from `/proc/vmcore` (`--dump-dmesg`) for the stop code and the log file. |
| `/lib/x86_64-linux-gnu/*`, `/lib64/ld-linux-x86-64.so.2` | The shared libraries of `makedumpfile` and the renderer (including `libqrencode.so.4`). |
| `/lib/modules/<kver>/...` + `/modules.base`, `/modules.drm` | A small module set from the stock kernel. `modules.base`: btrfs, ext4, the ATA/AHCI/PIIX/SD/virtio_blk/NVMe block drivers, evdev, USB HID/xHCI/EHCI/OHCI/UHCI for keyboards. `modules.drm`: bochs, virtio-gpu, cirrus. |

The renderer is PID 1. It mounts `/proc`, `/sys` and devtmpfs `/dev` itself,
loads the modules with `finit_module`, extracts the dmesg, writes the log,
opens `/dev/fb0`, and draws the screen. There is no shell, no udev and no
systemd in the crash kernel.

`config/crash-screen/` holds the source, the font generator and the generated
font header. `scripts/build-crash-screen.sh [--fonts]` rebuilds the binary in a
`debian:13.8` container and, with `--fonts`, regenerates the fonts and logo.

### Framebuffer

The renderer writes directly to `/dev/fb0` (`FBIOGET_VSCREENINFO`,
`FBIOGET_FSCREENINFO`, `mmap`). It handles 32, 24 and 16 bpp framebuffers and
any resolution.

- **UEFI**: the stock kernel has `CONFIG_FB_EFI=y` built in, so efifb binds the
  GOP framebuffer when the kernel is booted through the EFI stub (tested in
  QEMU/OVMF: 1280x800x32). (Debian's kernel has `CONFIG_DRM_SIMPLEDRM`
  disabled.)
- **BIOS**: `CONFIG_FB_VESA=y` is built in and binds the VBE framebuffer that
  GRUB sets up.
- **No firmware framebuffer**: the renderer loads the DRM modules from
  `modules.drm` and retries `/dev/fb0` (bochs for QEMU std VGA, virtio-gpu for
  virtio, cirrus for cirrus). This is the path taken under UEFI after `kexec`
  in QEMU/OVMF: the crash kernel does not inherit the EFI GOP framebuffer, so
  it uses bochs-drm on QEMU std VGA (tested), virtio-gpu on virtio-vga
  (tested), or cirrus on cirrus-vga. The DRM fallback needs the 128 MB
  reservation; 96 MB ran out of memory loading these modules.
- **No framebuffer at all**: it falls back to the serial console, prints the
  stop code, reason, task, kernel, timestamp and log status, waits the
  countdown and reboots.

### Reboot

After the countdown (30 s) or on **Enter**, `/init` calls `sync()` and
`reboot(RB_AUTOBOOT)`. The crash kernel is not loaded as a normal boot target,
so the firmware boots the machine normally. If reboot fails, it retries and
then powers off. The **Restart options** page keeps the same countdown and
still defaults to this normal restart; choosing **Power off** calls
`sync()` and `reboot(RB_POWER_OFF)` (with the same reboot fallback if poweroff
fails).

## Screen

The main screen has a deep Celestial blue background (`#0a2a66`), the Celestial
logo, a large `:(`, the message **"Celestial ran into a problem and needs to
restart."**, the text "We're just collecting some error info, and then we'll
restart for you.", a countdown with a progress bar, the stop code, and a QR
code with the crash details.

Keys:

| Key | Action |
|---|---|
| **Space** | Show the details screen (same screen: Space returns; Esc also returns) |
| **O** | Open the Restart options page (also from the details screen) |
| **Up / Down** | On the Restart options page: move the highlight (keys 1 and 2 also select) |
| **Enter** | Restart now from the main or details screen; on the options page run the selected choice |
| **Esc** | On the Restart options page: go back to the main screen |

The details screen shows the stop code, panic reason, task, kernel, timestamp,
hostname, log path and the tail of the crashed kernel's dmesg. It keeps the
countdown running and shows the remaining seconds.

The Restart options page lists plain-word choices and keeps the countdown
running:

- **Full restart (normal boot)** - the same action as Enter: normal reboot.
- **Power off** - powers the machine off.

It does not list **Restart userspace (Soft Reboot Low)** or **Restart kernel
(Soft Reboot High)**, and the page says why: those actions need the running
Celestial system (systemd and `/usr/libexec/celestial-restart-helper`). The
panic crash kernel runs from a small initrd with only `/init`, `makedumpfile`,
its libraries and a few modules, inside the fixed 128 MB crash reservation; it
has no systemd, no helper and no `kexec-tools`. The userspace crash screen
(not the panic screen) has all three levels; see `doc/md/restart-options.md`.

Serial input on `/dev/ttyS0` also accepts Space, O, 1, 2 and Enter (and Esc as
byte 27), so the screen and its options page can be driven from the serial
console. Serial output gets a line per stage (`celestial-crash: stop code:
...`, `log saved to ...`, `crash screen up`, `restart options view`).

The QR code encodes the crash details as text: stop code, kernel, task,
timestamp and the saved log path (or `Log: not saved`).

The stop code is derived from the panic reason, for example:

| Panic reason | Stop code |
|---|---|
| `sysrq triggered crash` | `CELESTIAL_SYSRQ_TRIGGERED_CRASH` |
| no panic line in the dmesg | `CELESTIAL_KERNEL_PANIC` |

Rule: the reason is uppercased, runs of non-alphanumeric characters become one
`_`, trailing `_` is removed, at most 36 characters are kept, and
`CELESTIAL_` is prepended. The task name from the dmesg (`Comm:` / `task:`) is
kept in the log metadata and on the details screen.

## Panic log

### Where it is saved

The crash initrd scans the block devices in `/dev` (SATA, IDE, virtio, NVMe,
MMC) and saves the log, best effort, to the first Celestial system it finds:

1. **Installed Celestial on btrfs**: it mounts the btrfs top level
   (`subvolid=5`), checks `/mnt/@/etc/celestial` or
   `/mnt/@/etc/os-release` for `ID=celestial`, and writes to the **`@log`
   subvolume** at `<@log>/celestial-crash/`. In the running installed system
   this is the directory **`/var/log/celestial-crash/`**.
2. **Fallback on the same btrfs system**: `@/var/log/celestial-crash/`
   (visible as `/var/log/celestial-crash/` when `@log` cannot be written).
3. **Fallback on an ext4 Celestial root**: `/var/log/celestial-crash/`.

The log path shown on screen and written to the drop-in is always the logical
installed-system path, `/var/log/celestial-crash/<file>`.

On a live session booted from the ISO with no installed Celestial disk, there
is no writable Celestial filesystem: the screen says `Log not saved: no
writable Celestial filesystem` and the serial console says the same. The crash
screen itself still works. pstore is not used.

### File name and format

One file per crash:

```
/var/log/celestial-crash/crash-YYYYMMDD-HHMMSS.log
```

The timestamp is UTC at crash time. The file is UTF-8 text: a short `key:
value` metadata header, the line `--- dmesg ---`, then the full crashed kernel
dmesg from `makedumpfile --dump-dmesg /proc/vmcore`. Example:

```
Format: 1
Timestamp: 2026-12-16T06:45:12Z
Stop-Code: CELESTIAL_SYSRQ_TRIGGERED_CRASH
Kernel: 6.12.118+deb13-amd64
Task: bash
Panic-Reason: sysrq triggered crash
Hostname: celestial
--- dmesg ---
[    0.000000] Linux version 6.12.118+deb13-amd64 ...
...
[  123.456789] sysrq: Trigger a crash
[  123.456790] Kernel panic - not syncing: sysrq triggered crash
```

Header fields:

| Field | Meaning |
|---|---|
| `Format` | Format version, currently `1` |
| `Timestamp` | ISO 8601 UTC (`YYYY-MM-DDTHH:MM:SSZ`) |
| `Stop-Code` | The stop code shown on the screen |
| `Kernel` | Kernel release from the crashed kernel's dmesg (`Linux version ...`), or the crash kernel's `uname -r` |
| `Task` | `Comm:` or `task:` from the panic dmesg, or `unknown` |
| `Panic-Reason` | Text after `Kernel panic - not syncing:`, or `kernel panic` |
| `Hostname` | Passed from the running system on the crash kernel command line |

A post-reboot reader can list `/var/log/celestial-crash/crash-*.log` sorted by
name (which is time order), read lines up to `--- dmesg ---` as metadata, and
ignore malformed files. There is one file per crash and no separate index or
symlink; the newest crash is the last name.

### Best-effort limits

The crash kernel mounts the crashed filesystem read-write to write the log.
Only btrfs and ext4 are in the crash initrd, and only the block drivers listed
above. An encrypted root, an XFS root, a root on USB storage or a disk that is
not detected by those drivers leaves the log unsaved; the screen says so.

## Size and RAM cost

Exact numbers from the test build are recorded in
`doc/crash-screen-verification/README.md`. Summary:

- Added Debian packages: `kexec-tools` and `makedumpfile` (plus their
  dependencies), in `config/package-lists/calamares.list.chroot`.
- Added files in the image: the compiled renderer (188,648 bytes after the
  Restart options page; 184,392 bytes before), the logo
  (98,294 bytes), the setup script (7,891 bytes), the systemd unit, the sysctl
  drop-in and the config file. The crash initrd is built at boot and not
  stored in the image.
- Added packages: 12 packages (packages and versions are in
  `doc/crash-screen-verification/README.md`).
- ISO size increase: **0 bytes**. The built ISO is 2,113,929,216 bytes, the
  same size as the baseline build without the feature; the compressed
  filesystem grew by 319,488 bytes, which fits in xorriso's cylinder padding
  (the ISO size is aligned to cylinder blocks).
- Crash initrd: 5,428,359 bytes (about 5.2 MiB), built at boot in `/run` and
  deleted after `kexec -p`.
- Reserved RAM: 128 MB at 512 MB–3 GB of RAM and above 3 GB, none below
  512 MB.

## Testing

The test build and QEMU runs are described in
`doc/crash-screen-verification/README.md`, with commands, logs and screenshots.
In short:

- `doc/login-restart/README.md` records the Restart options rebuild and QEMU
  checks for this kernel crash screen and the userspace crash screen.
- `scripts/smoke-crash-screen.sh --live ISO` boots the ISO live in QEMU, logs
  in on serial, triggers `echo c > /proc/sysrq-trigger`, photographs the crash
  screen and the details view, and checks that the machine reboots.
- `scripts/smoke-crash-screen.sh --installed DISK` boots an already installed
  Celestial disk, triggers the panic, checks the crash screen, the log file
  under `/var/log/celestial-crash/` after the automatic reboot, and the reboot
  itself.
- `--uefi` boots the live kernel and initrd with OVMF (UEFI stub) and the ISO
  as CD-ROM. The scripts use `scripts/calamares-qmp.py` and
  `scripts/serial-run.py`.

## Risks and limits

- **Real GPUs**: the crash screen needs a linear framebuffer from the firmware
  (efifb on direct UEFI boot, vesafb on BIOS) or one of the DRM modules in the
  crash initrd (bochs, virtio-gpu, cirrus). In the QEMU/OVMF test the crash
  kernel after `kexec` did not inherit the EFI GOP framebuffer, so it used
  bochs-drm. A real GPU without one of those three drivers (Intel, AMD, NVIDIA)
  may get only the serial fallback, not the screen. Only the stock kernel's
  built-in efifb/vesafb and the three small DRM drivers are tried; no GPU
  firmware is loaded in the crash kernel.
- **Keyboard**: PS/2 (`atkbd`/`i8042`) is built in; USB keyboards rely on the
  USB HID/xHCI/EHCI/OHCI modules in the crash initrd and work after those
  load. The serial console accepts Space and Enter as a fallback.
- **`makedumpfile`**: if `/proc/vmcore` is missing or `--dump-dmesg` fails, the
  log is still written (empty dmesg) and the stop code falls back to
  `CELESTIAL_KERNEL_PANIC`.
- **kexec under lockdown/Secure Boot**: `celestial-crash-setup` uses the
  classic `kexec_load` syscall (`kexec -c -p`). A kernel running with lockdown
  may refuse it; the preload unit then fails and the machine keeps the
  `panic=30` fallback (plain reboot), without the crash screen.
- **Crash kernel hang**: if the crash kernel itself hangs before the screen
  starts, there is no watchdog; `panic=10` only covers a crash kernel panic.
- **Hibernation/Fast Startup**: after a hibernate resume the preloaded crash
  kernel is not reloaded unless the preload unit runs again; a panic after a
  resume may not take the crash screen.
- **Reserved RAM** is taken at boot whether or not a panic happens.
