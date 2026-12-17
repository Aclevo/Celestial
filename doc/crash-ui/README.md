# Celestial Crash Screen and Crash Reports

Two pieces that make a failure visible without a desktop:

1. **Userspace crash screen** - a full-screen Celestial screen when the system
   still has userspace: a boot failure, emergency/rescue mode, a failed
   critical service, or the display manager failing for good.
2. **Post-reboot crash report window** - after the next Plasma login, a small
   non-blocking window says "Celestial crashed at <time>" with the stop code,
   **View details** (opens the saved log) and **Dismiss** (marks it seen). A
   simple viewer lists every saved report.

No upload and no network are used.

## The crash screen

Note: the SysRq kernel panic crash screen was unified with this userspace
screen in the `fix-crash-sysrq` change. Both now show the same dark layout,
text, stop code `KERNEL_PANIC`, help QR code and restart-options rows; see
`doc/crash-screen.md`.

`celestial-crash-screen` draws directly to the kernel framebuffer
(`/dev/fb0`) on a free virtual terminal (VT 2 for the service). It needs no
desktop, no X server and no window manager. It switches the VT to graphics
mode (`KDSETMODE`) so the console cursor cannot draw over the picture. If the
kernel has no fbdev device but has DRM, the wrapper starts the same screen in
a full-screen GTK window under a bare `xinit` X server.

The screen shows:

- the Celestial logo and a big sad face in Celestial blue,
- **Celestial ran into a problem** and one short sentence about the failure,
- the **STOP CODE** (for example `BOOT_FAILURE`, `DISPLAY_MANAGER_FAILED`,
  `UNIT_FAILED`, `KERNEL_PANIC`) and the reason (the failed unit or error),
- a QR code with the help link (`HELP_URL` plus `?stop=<CODE>`), encoded by
  `libqrencode.so.4` (already in the image for `systemd-bsod`), no new package,
- **D Show details**, **O Restart options**, **R Restart now**,
  **Esc Close screen**.

The details page shows the stop code, reason, unit, time, kernel, hostname,
failed units, the last 40 journal lines and what to try. Up/Down/PgUp/PgDn
scroll it; D or Esc goes back; O opens Restart options; R restarts.

The **Restart options** page (press **O** on the main or details screen) lists
three plain-word choices: **Restart userspace (Soft Reboot Low)**,
**Restart kernel (Soft Reboot High)** and **Full restart**. Up/Down (or keys
1/2/3) selects a choice, Enter runs it, R still does the normal immediate
restart, and Esc goes back. The screen runs as root, so it calls
`/usr/libexec/celestial-restart-helper` directly with `userspace`, `kernel` or
`reboot` (no polkit prompt). If the helper fails, the page shows its error and
keeps running. The kernel panic crash screen (the SysRq/kexec crash kernel)
shows the same dark screen, wording, stop code vocabulary, keys and Restart
options rows; rows 1 and 2 show `... is not available from the kernel crash
screen.` because the panic crash initrd has no systemd or restart helper. See
`doc/crash-screen.md`.

The palette matches the recovery screen (`#14181d` background, `#232a33`
panels, `#cfd8e3` body, `#f2d44c` stop code) and uses Celestial's blue
(`#4040d9`), Noto Sans and DejaVu Sans Mono. The report window uses the same
words, colours and fonts so the two feel like one product.

### How it starts on each failure

| Failure | Starter |
|---|---|
| Boot failure / emergency (`systemd.unit=emergency.target`, failed `local-fs.target`, ...) | `emergency.target.wants/celestial-crash-screen@emergency.service` starts `celestial-crash-screen@.service` with instance `emergency` (`BOOT_FAILURE`) |
| Rescue mode | `rescue.target.wants/celestial-crash-screen@rescue.service` starts the same template with instance `rescue` (`BOOT_FAILURE`) |
| Failed critical service | `celestial-crash-monitor.service` polls `systemctl --failed` every 3 s and starts `celestial-crash-screen@critical.service` for a unit listed in `CRITICAL_UNITS` (`UNIT_FAILED`, or `DISPLAY_MANAGER_FAILED` for sddm) |
| Display manager failing for good | `sddm.service.d/60-celestial-crash.conf` adds `OnFailure=celestial-crash-screen@sddm.service`; sddm is `Restart=always`, so it reaches this only after its start limit fails it (`DISPLAY_MANAGER_FAILED`) |
| Manual / test | `celestial-crash-screen [--stop-code CODE] [--reason TEXT] [--unit UNIT] [--save-report] [--render-to FILE]` |

The template unit `celestial-crash-screen@.service` runs
`/usr/local/libexec/celestial-crash-screen-start --save-report --vt 2 --unit %i`.
It sets `DefaultDependencies=no` so `systemd.unit=emergency.target` (which
isolates away `sysinit.target`) does not delete the screen's start job. It
conflicts with `sddm.service` and is ordered after it, so a critical-unit or
sddm screen stops X/Plasma and releases the DRM master before drawing to
`/dev/fb0`; otherwise X keeps scanning out its own framebuffer and the screen
is hidden (the single-instance lock also blocks the next trigger). The
wrapper loads `evdev` (plus `atkbd` and `usbhid`), loads common DRM drivers if
`/dev/fb0` is missing, waits for input and framebuffer devices, falls back to
`xinit` on DRM, and the screen holds a single-instance lock so two triggers
cannot draw over each other.
Esc closes the screen and returns to the previous VT (the emergency shell is
still on VT 1).

On an installed system the service also saves a report to
`/var/log/celestial-crash/`, so the next Plasma login shows the report window
for a userspace crash as well. The live medium skips saving reports.

The in-initrd failure path still uses Debian's stock `systemd-bsod`; this work
replaces the userspace half after switch-root.

### Manual command and test helpers

```bash
celestial-crash-screen                      # show on demand (desktop window or framebuffer)
celestial-crash-screen --stop-code MANUAL --reason "Test"
celestial-crash-screen --render-to /var/tmp/main.png
celestial-crash-screen --render-to /var/tmp/details.png --details-view
celestial-crash-screen --render-to /var/tmp/options.png --options-view
celestial-crash-screen --fb --vt 2 --save-report --unit sddm
```

## Crash report format

Reports live in `/var/log/celestial-crash/` on the installed system (its
`/var/log` is the separate `@log` subvolume, so reports survive a root
rollback). The primary format is one log file plus a small meta file with the
same stem:

```
/var/log/celestial-crash/20261216-123456-KERNEL_PANIC.log
/var/log/celestial-crash/20261216-123456-KERNEL_PANIC.meta
```

The meta file is UTF-8 `key=value` lines:

```
timestamp=2026-12-16T12:34:56+00:00
stop_code=KERNEL_PANIC
kernel=6.12.118+deb13-amd64
reason=Kernel panic during boot
unit=
```

`timestamp`, `stop_code` and `kernel` are the fields the window needs;
`reason` and `unit` are optional. The log file is plain text; the crash screen
puts a short header there too.

The reader (`crash_reports.py`) also accepts:

- `<stem>.log` + `<stem>.log.meta` (meta name with `.log` kept),
- `<stem>.log` + `<stem>.meta` (primary),
- JSON meta as `<stem>.json` or `<stem>.log.json` (`{"timestamp": ...}`),
- `key: value` lines as well as `key=value`,
- case-insensitive key names and common aliases (`time`, `date`, `stop`,
  `error`, `kernel_version`, `message`, `failed_unit`, ...),
- any other file in the directory that has a meta file next to it, and any
  `*.log` file with no meta (mtime as timestamp, stop code `UNKNOWN`),
- meta header lines at the top of a log when no meta file exists.

Files ending `.meta`, `.json`, `.md`, `.swp`, `.tmp` and hidden files are
never listed as reports. Reports are listed newest first by meta timestamp,
then file mtime. Both the writer and the reader use permission `0644` for
reports and `0755` for the directory, so a normal user in Plasma can read them.

Seen state is per user, in
`~/.local/state/celestial-crash-reports.json` (`XDG_STATE_HOME` respected):
a report name maps to its mtime and size, so a replaced file is new again.
**Dismiss** marks only the shown report as seen. The autostart entry runs
`celestial-crash-report --check` after the Plasma panel starts; if no
unreported report exists the process exits without a window. The **Crash
Reports** launcher (`celestial-crash-report --viewer`) lists every saved report
and its log. `celestial-crash-report --list` prints the same data without a
display, for tests.

## Installed files

All live in `config/includes.chroot`, so the live image and every installed
system get them:

- `/usr/local/bin/celestial-crash-screen` - renderer, keys, report writer
- `/usr/local/libexec/celestial-crash-screen-start` - fbdev/DRM wrapper
- `/usr/local/bin/celestial-crash-monitor` - critical-unit monitor
- `/usr/local/bin/celestial-crash-report` - post-login window and viewer
- `/usr/local/lib/celestial/crash_reports.py` - shared reader/writer
- `/usr/share/celestial/crash/Celestial.png` - 256 px logo (16 kB)
- `/etc/celestial/crash-screen.conf` - `HELP_URL`, `CRITICAL_UNITS`
- `/etc/systemd/system/celestial-crash-screen@.service`
- `/etc/systemd/system/celestial-crash-monitor.service`
- `/etc/systemd/system/sddm.service.d/60-celestial-crash.conf`
- wants symlinks for `emergency.target`, `rescue.target` and
  `multi-user.target` (the monitor)
- `/etc/xdg/autostart/celestial-crash-report.desktop`
- `/usr/share/applications/celestial-crash-report.desktop`

No Calamares target script change was needed: unpackfs copies the squashfs,
including the systemd units and wants symlinks, into the installed system.

## Shared files touched

- `config/package-lists/calamares.list.chroot` - adds `python3-pil`
- `scripts/build-iso-rootless.sh` - runs the new gate as the seventh gate
- `scripts/build-iso-fast.sh` - runs the new gate as the seventh gate; also
  skips symlinks when restoring modes (Python 3.14) and uses `LC_ALL=C` with
  `comm` in the release merge
- `scripts/check-crash-ui.sh` - new gate (source tree or sealed squashfs);
  the `login-restart` follow-up extends it with the Restart options checks
- `doc/login-restart/README.md` - verification record for the login-screen
  and crash-screen Restart options follow-up

## Size cost

The final rebuilt ISO (with the `Conflicts=sddm.service` and `After=...
sddm.service` lines) is 2,113,929,216 bytes, the same size as the v5.1 release
ISO (2,113,929,216 bytes): 0 bytes difference in total ISO size. The added unit
lines did not change the ISO size.

Measured compressed cost inside `filesystem.squashfs` (packed with the
image's `zstd -b 1M -Xcompression-level 15` settings):

- new screen/report files (scripts, shared module, wrapper, config, units,
  desktop entries, logo): 86,536 bytes raw -> 32,768 bytes compressed
- `python3-pil` (`11.1.0-5+deb13u4`, the only new package): 114 files,
  1,745,196 bytes raw -> 495,616 bytes compressed; 513 kB to download
  (512,788 bytes) and 1,879 kB installed per `dpkg`
- together: 532,480 bytes (about 520 KiB) compressed

`libqrencode.so.4` is already in the image for `systemd-bsod`. The new files
are about 70 kB of text plus a 16 kB logo; nothing was added to the initramfs.

## Tests

All checks ran in `/var/tmp` on the `crash-ui` worktree.

- `scripts/check-crash-ui.sh` (source tree): `check-crash-ui: OK`.
- Build gates on the sealed `filesystem.squashfs` (special-modes,
  package-manifest, image-hygiene, desktop-entries, fast-startup,
  recovery-mode, `check-crash-ui`): 113 PASS, 0 FAIL on the final rebuilt ISO;
  `check-crash-ui: OK`.
- Live ISO, `systemd.unit=emergency.target` QEMU test
  (`/var/tmp/crashui-qemu/live-emergency/test.log`): 5/5 passed - screen
  starts by itself, OCR sees `BOOT_FAILURE`, D opens details, details shows
  the stop code, R restarts the VM. Screenshots `01-emergency-main.png` and
  `02-emergency-details.png`.
- Fresh Calamares install of the rebuilt `iso/celestial-5.0.0-rootless-amd64.iso`:
  `calamares-smoke: OK (all checks passed)`.
- Installed-disk test (`/var/tmp/crashui-qemu/installed-test.sh`) on the fresh
  installed qcow2: `RESULT fails=1` (only the OCR misread below).
  - emergency screen: 10/10 PASS - boot and serial login, sddm `OnFailure`,
    emergency target wants the screen, monitor enabled, Pillow 11,
    emergency screen shown, `BOOT_FAILURE`, D details, details stop code,
    R restarts cleanly.
  - report window: PASS - saved report, window appears after Plasma login,
    `View details` opens the viewer and shows the log, `Close` returns to the
    window, `Dismiss` closes it, seen state file written, `--list` marks the
    report seen, report process exits after Dismiss. The window visually
    shows `KERNEL_PANIC` (`03-report-window.png`); tesseract misread the
    yellow monospace code on one run, which is the only OCR-only FAIL.
  - after reboot: PASS - report stays dismissed, no report process, Plasma
    logs in again.
  - critical unit and failed sddm: PASS - the monitor shows the crash screen
    with `UNIT_FAILED` (`05-critical-unit.png`), and failed sddm shows
    `DISPLAY_MANAGER_FAILED` (`06-sddm-failed.png`). Both passed on the fresh
    install from the rebuilt ISO, where the unit stops sddm before drawing to
    `/dev/fb0`.
  - The only FAIL is the OCR check of the report window stop code
    (`03-report-window.png`); the screenshot and the viewer clearly show
    `KERNEL_PANIC`. All other report-window checks passed.

## Risks and limits

- Direct `/dev/fb0` drawing assumes the kernel exposes a framebuffer
  (`simpledrm`, `bochs-drm`, `efifb`, `vesafb`, ...). The DRM fallback runs a
  bare `xinit` X server and a GTK3 window; if both are unavailable the service
  exits and the VT keeps the console message. The in-initrd crash path still
  uses stock `systemd-bsod`.
- The crash screen is keyboard-only (physical or QEMU keyboard through evdev).
  A machine with no keyboard on the console can still reboot with the power
  button or from another VT (Ctrl+Alt+F1 for the emergency shell).
- The Restart options page calls the restart helper as root, as the rest of
  the screen does. If the helper is missing or an action fails (for example
  kexec under kernel lockdown), the error stays on the page and nothing is
  restarted. On the live medium the userspace level can end the live session;
  the helper's own checks apply as for the desktop menu.
- The critical-unit list is policy: a failed unit not in `CRITICAL_UNITS` does
  not open the screen. sddm is also caught by `OnFailure` after its start limit.
- The QR code encodes a help URL from `HELP_URL`; the default points at the
  Celestial issue tracker. Change it in `/etc/celestial/crash-screen.conf` if
  the project moves its help page.
- The report window opens when a report is new for that user. If a user views
  details and closes the viewer without pressing Dismiss, the report is still
  unreported and appears again at the next login.
- `python3-pil` adds about 1.9 MB installed; the rest is small text and one
  16 kB logo. Nothing was added to the initramfs.
