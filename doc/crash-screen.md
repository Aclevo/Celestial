# Celestial crash screen

When the Celestial kernel panics, the machine shows the same dark Celestial
crash screen as the Crash Screen Command (`celestial-crash-screen`): the
Celestial logo, the sad face, **Celestial ran into a problem**, the **STOP
CODE** card with `KERNEL_PANIC`, the help-link QR code, the key buttons (D
Show details, O Restart options, R Restart now, Esc Restart now), a countdown
with a progress bar and the log status. The SysRq panic
(`echo c > /proc/sysrq-trigger`) and every other kernel panic use this screen.
It saves the panic log on a best-effort basis and reboots by itself after about
30 seconds. The userspace Crash Screen Command and the kernel crash screen
share the same palette (`#14181d` background, `#4040d9` blue accent, `#f2d44c`
yellow), wording, stop-code vocabulary and restart-option rows.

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
2. Uses the saved crash initrd `/var/cache/celestial/crash/initrd-<kver>.img`
   when its key file `initrd-<kver>.key` matches the current inputs. The key
   covers the kernel file, this script, the crash screen and logo,
   `makedumpfile`, `modules.dep` and the shared libraries. If the saved image
   is missing or stale, the script builds it in `/run/celestial-crash/initrd.img`
   and saves it in `/var/cache/celestial/crash/` for the next boot. The saved
   copy lives on `@cache`, outside `@`, so snapshots do not churn it.
3. Loads the running kernel image `/boot/vmlinuz-$(uname -r)` with that initrd
   using `kexec -p`:
   `rdinit=/init console=ttyS0,115200 quiet loglevel=3 nr_cpus=1 reset_devices
   irqpoll panic=10 celestial.crash=1 celestial.crash_timeout=30
   celestial.hostname=<hostname> celestial.help_url=<HELP_URL>`.
   The saved image is not deleted after the load; a temporary boot-built image
   is deleted again after the load.
4. Asserts `/sys/kernel/kexec_crash_loaded` is `1`.

The saved image is built ahead of time by:

- the installer: `celestial-initramfs` runs in the Calamares target chroot;
- `sudo celestial-initramfs`: it refreshes the saved image for every installed
  kernel after dracut builds its initrd;
- a kernel update: `/etc/kernel/postinst.d/zz-celestial-crash` rebuilds the
  saved image for the new kernel (`postrm` removes it for a removed kernel);
- any other change (for example an ISO update or an edited crash setup): the
  key no longer matches at boot, so the service rebuilds and saves the image
  once. This is the fallback; it keeps the crash screen correct without a
  separate trigger for every possible change.

The crash kernel is the stock trixie kernel. `panic=10` in the crash kernel
makes the machine reboot if the crash screen itself panics.

`/etc/celestial/crash-screen.conf` holds `ENABLED=yes` and `TIMEOUT=30`.

### Crash initrd

The initrd is built from files that are already in the image, so the ISO does
not carry a second initrd. The installed system keeps a saved copy in
`/var/cache/celestial/crash/`; the live medium builds it at boot. It contains:

| Path | Content |
|---|---|
| `/init` | The crash screen renderer, a C program (`config/crash-screen/crash-screen.c`). It is static UI code with embedded bitmap fonts (generated from Noto Sans and DejaVu Sans Mono, the same fonts as the userspace screen) and logo, linked only against libc and libqrencode. |
| `/usr/lib/celestial/crash/logo.ppm` | 72x72 Celestial logo in light ice blue and yellow, composited on the dark card background (`#232a33`). |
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

After the countdown (30 s), **R**, **Enter** on **Full restart**, or **Esc** on
the main screen (or **Q** on any screen), `/init` calls `sync()` and
`reboot(RB_AUTOBOOT)`. The crash kernel
is not loaded as a normal boot target, so the firmware boots the machine
normally. If reboot fails, it retries and then powers off. The **Restart
options** page keeps the same countdown and three rows as the userspace screen:
**Restart userspace (Soft Reboot Low)**, **Restart kernel (Soft Reboot High)**
and **Full restart**. The panic crash kernel runs from a small initrd with only
`/init`, `makedumpfile`, its libraries and a few modules, inside the fixed
128 MB crash reservation; it has no systemd, no helper and no `kexec-tools`.
Row 3 (**Full restart**, or **Enter** on it) reboots. Rows 1 and 2 show a yellow
message, `<title> is not available from the kernel crash screen.`, and change
nothing. The kernel screen also accepts **P** to power off (`sync()` and
`reboot(RB_POWER_OFF)`, with the same reboot fallback if poweroff fails); the
footer shows `P: Power off`. The userspace screen does not need that key
because its options call the restart helper; see `doc/md/restart-options.md`.

## Screen

The main screen has the same dark design as the userspace Crash Screen Command:
background `#14181d`, top accent bar `#4040d9`, the Celestial logo and **Crash
screen**, the title **"Celestial ran into a problem"**, the message **"The
kernel stopped with a panic."** for `KERNEL_PANIC`, the **STOP CODE** card with
the yellow stop code and the panic reason, a **Scan for help** QR code, key
buttons **D Show details**, **O Restart options**, **R Restart now** and **Esc
Restart now**, and the note **"Saved locally. Nothing is uploaded."** The userspace
Crash Screen Command keeps **Esc Close screen** because its Esc really closes
the screen. The
kernel screen adds a countdown with a progress bar (`Restarting in N seconds`)
between the STOP CODE card and the buttons, and a log status line at the bottom
left (`Log saved: ...` or `Log not saved: ...`). The header, cards, buttons,
fonts, colors and text are the same as the userspace screen.

Keys:

| Key | Action |
|---|---|
| **D** / **Enter** / **F1** | Show the details screen from the main screen (**Space** is kept as an alias for older tests) |
| **O** | Open the Restart options page (also from the details screen) |
| **R** | Restart now from the main, details or options screen |
| **Esc** / **Q** | Kernel screen: **Esc** and **Q** restart now from the main screen (same as **R**); **Q** also restarts now from details and options. The userspace Crash Screen Command closes its screen with **Esc** or **Q**. |
| **Up / Down** | On the details screen: scroll the panic log. On the Restart options page: move the highlight (keys 1, 2 and 3 also select) |
| **PgUp / PgDn** | On the details screen: scroll one page |
| **Enter** | On the details screen: go back to the main screen. On the Restart options page: run the selected row |
| **Esc** | On the Restart options page: go back to the main screen. On the details screen: go back to the main screen |

The details screen shows the stop code, reason, unit, task, time, kernel,
hostname, help URL and log path, then the tail of the crashed kernel's dmesg.
It keeps the countdown running and shows the remaining seconds.

The Restart options page lists the same three plain-word rows as the userspace
screen and keeps the countdown running:

- **Restart userspace (Soft Reboot Low)** - not available from the kernel crash screen (yellow message).
- **Restart kernel (Soft Reboot High)** - not available from the kernel crash screen (yellow message).
- **Full restart** - normal reboot, the same action as R.

**P** powers the machine off from the options page (kernel screen only; shown
in the footer). Rows 1 and 2 need the running Celestial system (systemd and
`/usr/libexec/celestial-restart-helper`), which the panic crash initrd does not
have.

Serial input on `/dev/ttyS0` also accepts D, O, R, P, Q, 1, 2, Enter, Space and
Esc (byte 27), so the screen and its options page can be driven from the serial
console. Serial output gets a line per stage (`celestial-crash: stop code:
...`, `log saved to ...`, `crash screen up`, `restart options view`).

The **Scan for help** QR code encodes the help URL with the stop code:
`<HELP_URL>?stop=KERNEL_PANIC` (the default `HELP_URL` is the Celestial issue
tracker; set it in `/etc/celestial/crash-screen.conf`). The panic crash kernel
receives it on its command line (`celestial.help_url=<HELP_URL>`).

The kernel panic stop code is always `KERNEL_PANIC`, the same code as the
userspace screen's kernel-panic message. The panic reason (`sysrq triggered
crash` for a SysRq crash, or the text after `Kernel panic - not syncing:`) stays
in the details screen and in the log metadata (`Panic-Reason`). The task name
from the dmesg (`Comm:` / `task:`) is kept in the log metadata and on the
details screen.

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
Stop-Code: KERNEL_PANIC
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
- Added files in the image: the compiled renderer (384,528 bytes with the
  unified dark screen and fonts), the generated logo (15,565 bytes), the setup
  script, the systemd unit, the sysctl drop-in, the config file and the two
  small kernel hooks. The crash initrd is not stored in the ISO; the installed
  system saves it in `/var/cache/celestial/crash/` (`@cache`).
- Added packages: 12 packages (packages and versions are in
  `doc/crash-screen-verification/README.md`).
- ISO size increase: **0 bytes**. The built ISO is 2,113,929,216 bytes, the
  same size as the baseline build without the feature; the compressed
  filesystem grew by 319,488 bytes, which fits in xorriso's cylinder padding
  (the ISO size is aligned to cylinder blocks).
- Crash initrd: about 5.8 MiB gzip-compressed (6,050,161 bytes; 9,345,536
  bytes uncompressed on the trixie kernel). It is built at boot on the live
  medium and deleted after `kexec -p`; on an installed system a saved copy of
  about 5.8 MiB stays in `/var/cache/celestial/crash/`.
- Reserved RAM: 128 MB at 512 MB–3 GB of RAM and above 3 GB, none below
  512 MB.

## Testing

The test build and QEMU runs are described in
`doc/crash-screen-verification/README.md`, with commands, logs and screenshots.
In short:

- `doc/login-restart/README.md` records the Restart options rebuild and QEMU
  checks for this kernel crash screen and the userspace crash screen.
- `scripts/smoke-crash-screen.sh --live ISO` boots the ISO live in QEMU, logs
  in on serial, shows the Crash Screen Command (`celestial-crash-screen --fb
  --vt 2 ...`) and photographs it, closes it, then triggers `echo c >
  /proc/sysrq-trigger`, photographs the main, details and options views, checks
  that both screens use the same dark palette and wording and match each other,
  and checks that the machine reboots.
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
  load. The serial console accepts D, O, R, P, Q, 1, 2, Enter, Space and Esc as
  a fallback.
- **`makedumpfile`**: if `/proc/vmcore` is missing or `--dump-dmesg` fails, the
  log is still written (empty dmesg) and the stop code is `KERNEL_PANIC` with
  reason `kernel panic`.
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
