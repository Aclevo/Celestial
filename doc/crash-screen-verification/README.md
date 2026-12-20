# Crash screen verification

This directory holds the evidence for the Celestial crash screen: QEMU
screenshots, serial logs and the crash log results. All tests ran without root
on the build laptop, with scratch files in `/var/tmp`.

## What changed in `fix-crash-sysrq`

Before this change there were two different crash screens:

| | Userspace Crash Screen Command | Old SysRq kernel crash screen | New SysRq kernel crash screen |
|---|---|---|---|
| Background | dark `#14181d` | blue `#0a2a66` | dark `#14181d` (same) |
| Title | Celestial ran into a problem | Celestial ran into a problem and needs to restart. | Celestial ran into a problem (same) |
| Stop code | `KERNEL_PANIC` for a kernel panic | `CELESTIAL_SYSRQ_TRIGGERED_CRASH` | `KERNEL_PANIC` (same) |
| Face / layout | cell sad face, STOP CODE card, help QR | `:(` text, plain stop-code line, details QR | cell sad face, STOP CODE card, help QR (same) |
| Keys | D/Enter details, O options, R restart, Esc close | Space details, O options, Enter restart | D/Enter/F1 details, Space alias, O options, R restart, Esc/Q close (same) |
| Options | 3 restart levels | Full restart (normal boot) + Power off | 3 same rows; rows 1/2 show "not available from the kernel crash screen", row 3 restarts; P powers off |

The kernel renderer now uses the same palette, 1280x800 layout, Noto Sans and
DejaVu Sans Mono bitmap fonts, logo, stop-code card, help-link QR
(`HELP_URL?stop=KERNEL_PANIC`) and key buttons as `celestial-crash-screen`.
The kernel screen keeps two kernel-only extras: the countdown with a progress
bar and the bottom-left log status (`Log saved: ...` / `Log not saved: ...`).

## Build metrics (test ISO)

Base: `celestial-5.2-rootless-amd64.iso` (SHA512SUMS in `iso/`).
Test ISO: `iso/celestial-5.2-rootless-amd64-test.iso`, built with
`scripts/build-iso-rootless.sh --test --no-run`.

| Item | v5.2 ISO | New test ISO | Difference |
|---|---:|---:|---:|
| ISO file size | 2,113,929,216 bytes | 2,114,060,288 bytes | +131,072 bytes (one cylinder block) |
| `live/filesystem.squashfs` | 1,698,217,984 bytes | 1,698,869,248 bytes | +651,264 bytes |
| Installed packages | 2,032 | 2,032 | 0 |

Added files in the image:

| File | Size |
|---|---:|
| `/usr/lib/celestial/crash/crash-screen` | 384,528 bytes |
| `/usr/lib/celestial/crash/logo.ppm` | 15,565 bytes |
| `/usr/local/sbin/celestial-crash-setup` | 7,972 bytes |
| systemd unit, sysctl drop-in, `/etc/celestial/crash-screen.conf` | small text files |

The installed system now keeps a saved crash initrd in
`/var/cache/celestial/crash/` (`@cache`), built by the installer, by
`celestial-initramfs` and by the kernel postinst hook; the boot service uses it
when its key matches and rebuilds it at boot when missing or stale. The live
medium still builds it at boot in `/run/celestial-crash/` and deletes it after
`kexec -p`. The 128 MB crash reservation is unchanged.

## Tests

### 1. Live BIOS, both paths

Command:

```
scripts/smoke-crash-screen.sh --live -o /var/tmp/crashsysrq-shots \
  iso/celestial-5.2-rootless-amd64-test.iso
```

QEMU: SeaBIOS, 2048 MB RAM, `-vga std`, live kernel and initrd unpacked from
the test ISO, ISO attached as CD-ROM.

Results (`crash-screen smoke: OK`):

- `crashkernel=512M-3G:128M,3G-:128M`, `kexec_crash_size` `134217728`,
  `kexec_crash_loaded` `1`, preload service `active`.
- **Path 1, Crash Screen Command**: ran
  `/usr/local/bin/celestial-crash-screen --fb --vt 2 --stop-code KERNEL_PANIC
  --reason 'sysrq triggered crash' --no-journal` on the serial console, took
  `crash-user-main-bios.png`, then sent Esc to close it.
- **Path 2, SysRq panic**: ran `echo c > /proc/sysrq-trigger`; the kexec crash
  kernel showed its screen. Stop code on serial: `stop code: KERNEL_PANIC
  (reason: sysrq triggered crash, task: tee, kernel: 6.12.118+deb13-amd64)`.
- Palette checks on both screenshots: background `(20,24,29)`, top bar
  `(64,64,217)`, card panel `(35,42,51)`, 1280x800.
- OCR checks on both screenshots: "Celestial ran into a problem", "The kernel
  stopped with a panic", "STOP CODE", "KERNEL PANIC", "Scan for help",
  "Show details", "Restart options", "Close screen".
- Pixel comparison of the two main screens (top 550 rows): less than 10 %
  differ, which proves the same layout, header, face, title, stop-code card, QR
  card and buttons.
- The details view shows "Crash details" and `KERNEL_PANIC` with the panic log
  tail; the options view shows the same three rows and `Full restart`.
- The countdown reached zero and the crash kernel called
  `reboot(RB_AUTOBOOT)`; QEMU with `-no-reboot` exited.
- No installed disk was attached: `Log not saved: no writable Celestial
  filesystem`.

Evidence: `crash-user-main-bios.png`, `crash-main-bios.png`,
`crash-details-bios.png`, `crash-options-bios.png`, `crash-serial-bios.log`,
`live-pre-bios.log`.

### 2. Live UEFI, both paths

Command:

```
scripts/smoke-crash-screen.sh --uefi -o /var/tmp/crashsysrq-shots \
  iso/celestial-5.2-rootless-amd64-test.iso
```

QEMU: OVMF (`OVMF_CODE.4m.fd` + `OVMF_VARS.4m.fd`), q35, 2048 MB RAM,
`-vga std`, EFI stub boot, ISO as CD-ROM.

Results (`crash-screen smoke: OK`):

- `FIRMWARE=UEFI`, same reservation and preload checks.
- Same two paths as BIOS: Crash Screen Command screenshot then SysRq panic
  screenshot; both pass palette, OCR and pixel-match checks.
- Stop code `KERNEL_PANIC`; details and options views pass; countdown reboots.

Evidence: `crash-user-main-uefi.png`, `crash-main-uefi.png`,
`crash-details-uefi.png`, `crash-options-uefi.png`, `crash-serial-uefi.log`,
`live-pre-uefi.log`.

### 3. Log saving to the Celestial `@log` subvolume

Command (live test ISO with an overlay of an installed Celestial disk as
`/dev/sda`):

```
qemu-img create -f qcow2 -b /var/tmp/crash-scratch/calamares4/work/installed.qcow2 \
  -F qcow2 /var/tmp/installed-overlay.qcow2
scripts/smoke-crash-screen.sh --live --disk /var/tmp/installed-overlay.qcow2 \
  -o /var/tmp/crashsysrq-disk-shots \
  iso/celestial-5.2-rootless-amd64-test.iso
```

Results (`crash-screen smoke: OK`):

- Both crash screen paths matched as in test 1.
- Serial log: `celestial-crash: stop code: KERNEL_PANIC (reason: sysrq
  triggered crash, task: tee, kernel: 6.12.118+deb13-amd64)` and `log saved to
  /var/log/celestial-crash/crash-20261217-181925.log`.
- The crash kernel rebooted by itself.

Evidence: `crash-disk-main-bios.png`, `crash-disk-serial-bios.log`.

### 4. Gates

`make check` against the sealed test squashfs passed all ten gates:
`check-special-modes`, `check-fast-startup`, `check-recovery-mode`,
`check-restart-options`, `check-crash-ui`, `check-boot-guard`,
`check-pre-update-snapshot`, `check-package-manifest` (2,032 packages),
`check-image-hygiene`, `check-desktop-entries`.

`scripts/check-crash-ui.sh` now checks both screens for the shared strings,
palette, `KERNEL_PANIC` stop code and three restart-option rows, and the report
reader self-test covers a kernel `Format: 1` log with `Stop-Code: KERNEL_PANIC`.
Source-mode check also passed.

## Not verified in this run

- Booting a freshly installed disk with the new ISO was not repeated here;
  log saving was checked through the live ISO with an installed disk attached
  (test 3). The installed boot path itself is the same kexec/SysRq code.
- Real GPUs and real hardware keyboards were not tested; all QEMU runs used
  `-vga std` (bochs-drm on BIOS, bochs-drm after kexec on UEFI) and serial/PS2
  input.

## Reproduce

```
scripts/build-crash-screen.sh --fonts
scripts/build-iso-rootless.sh \
  --reference /home/ob/Projects/Celestial/iso/celestial-5.2-rootless-amd64.iso \
  --work /var/tmp/celestial-fix-crashsysrq-build --test --no-run
make check \
  SQUASHFS=/var/tmp/celestial-fix-crashsysrq-build/binary/live/filesystem.squashfs \
  MANIFEST=/var/tmp/celestial-fix-crashsysrq-build/binary/live/filesystem.packages
scripts/smoke-crash-screen.sh --live iso/celestial-5.2-rootless-amd64-test.iso
scripts/smoke-crash-screen.sh --uefi iso/celestial-5.2-rootless-amd64-test.iso
```
