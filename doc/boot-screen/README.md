# Celestial boot screen

Celestial shows a graphical boot screen from the moment GRUB hands over to the
kernel until the login screen (or the installer, or Celestial Recovery). It is
a Plymouth theme with the same palette, logo, font and spacing as the Celestial
GRUB menu, SDDM login theme, Calamares branding, Celestial Recovery and crash
screen.

## What it looks like

- Dark Celestial background (`#14181d`) with the thin Celestial blue
  (`#4040d9`) bar across the top and the `#232a33` header divider with 5%
  margins, like the GRUB theme.
- The Celestial moon-and-star logo at the top left (64x64), the title
  `Celestial Linux` in Noto Sans Bold 32 and the muted subtitle
  `Starting up · L: boot messages` in Noto Sans Regular 16 (`#93a0ae`).
  On poweroff/halt the subtitle says `Shutting down · L: boot messages`, and
  on reboot it says `Restarting · L: boot messages`; the theme picks it from
  `Plymouth.GetMode()`.
- A small, calm spinner in the middle: twelve 8x8 dots in a ring at 20 fps,
  light Celestial blue (`#5c5cee`), one bright head with a fading trail. It
  does not delay boot or wait for an animation to finish.
- No boot log text by default. Press **L** (or **l**) to hide the spinner and
  show the recent kernel and systemd boot log inside the Celestial screen;
  press **L** again to hide the log and bring the spinner back. The log sits
  below the header divider so it does not overlap the logo or subtitle; the
  newest lines are at the bottom and long lines wrap. The display stays in
  Plymouth's graphical screen, not a plain text terminal (TTY).
- Why **L** and not **Esc**: `plymouthd` always handles Escape itself and
  swaps the theme for its built-in details plugin (the black text screen).
  Plymouth 24.004.60 has no configuration option to turn that off, and its
  keyboard-input callback never sees Escape. The theme catches **L** through
  `Plymouth.SetKeyboardInputFunction`. Escape still opens Plymouth's built-in
  details view as the fallback.
- The whole theme is about 11 KiB: one 64x64 logo, the pre-rendered title and
  subtitle, one 8x8 dot and two 1-pixel solid strips scaled at runtime. It
  needs no new package.
- The log rows come from a small helper,
  `/usr/local/sbin/celestial-plymouth-log`. Plymouth's script plugin has no
  file-read call, so the helper reads `journalctl -b -o cat` (falling back to
  `dmesg`), wraps the last 24 lines and sends each row with
  `plymouth update --status=@clog|<row>|<text>`. The theme stores those rows
  from `Plymouth.SetUpdateStatusFunction` and draws them with
  `Image.Text` in DejaVu Sans Mono when the log is visible. The keyboard
  callback only changes visibility; drawing runs from the 20 fps refresh
  callback, and the theme loads Pango with a tiny `Image.Text` warm-up at
  startup so the first log row after the root switch does not stall
  `plymouthd` or fall back to hex boxes. The root filesystem also carries the
  `Plymouth.ttf` and `Plymouth-monospace.ttf` font links that the initrd
  Plymouth hook creates, so Pango can still open the fonts after the root
  switch. The helper also runs in the initramfs as soon as Plymouth starts
  (systemd drop-in `plymouth-start.service.d/20-celestial-plymouth-log.conf`
  for the installed dracut initrd and the initramfs-tools hook
  `etc/initramfs-tools/hooks/celestial-plymouth-log` for the live initrd). It
  feeds `dmesg` rows there, so pressing L early in boot shows real kernel
  lines. A systemd service starts the root helper for the journal; drop-ins on
  `plymouth-halt`, `plymouth-reboot` and `plymouth-poweroff` start it again
  for the shutdown/reboot splash.

## Files

- `config/includes.chroot/usr/share/plymouth/themes/celestial/` - the theme:
  `celestial.plymouth` (Plymouth `script` plugin), `celestial.script` and the
  PNG assets
- `config/includes.chroot/etc/plymouth/plymouthd.conf` and
  `config/includes.chroot/usr/share/plymouth/plymouthd.defaults` - select
  `Theme=celestial` (was Debian's `ceratopsian`); the initrd plymouth hook
  uses both files. The `details`/`text` plugins stay in the initrd as the
  fallback if the theme or graphical mode fails
- `config/includes.chroot/usr/local/sbin/celestial-plymouth-log` - sends the
  recent boot/shutdown log rows to the theme
- `config/includes.chroot/usr/share/fonts/Plymouth.ttf` and
  `Plymouth-monospace.ttf` - the font links (to Noto Sans and DejaVu Sans
  Mono) that Pango resolves when it draws log rows after the root switch
- `config/includes.chroot/etc/systemd/system/celestial-plymouth-log.service` -
  starts the log helper early in boot, and the `plymouth-halt`/`-reboot`/
  `-poweroff` drop-ins start it for shutdown/reboot. The `plymouth-halt`
  drop-in also writes `/run/celestial/plymouth-halt`, and
  `celestial-halt-screen.service` (wanted by `halt.target`, ordered before
  `systemd-halt.service`) runs the helper with `--halt-screen` to send
  `@chalt` and hold the final screen
- `scripts/gen-plymouth-theme.py` - regenerates the PNG assets from Noto Sans
  and `assets/svg/Celestial.svg` (or `assets/png/Celestial.png`), including the
  boot, shutdown and reboot subtitles
- `scripts/build-iso-layers.sh` - refreshes the live initrd with the theme and
  `plymouthd.conf` when they change, so the stacked live ISO boots with it
- `config/includes.chroot/etc/calamares/scripts/celestial-target-setup.sh` -
  writes `/etc/default/grub.d/99-celestial-splash.cfg` in the installed system
  (`splash`, no `quiet`)
- `config/includes.chroot/etc/grub.d/41_celestial_snapshots`,
  `42_celestial_recovery`, `43_celestial_last_good_snapshot` - snapshot and
  recovery entries pass `splash` without `quiet`
- `tests/test-plymouth-theme.sh` - unit test for the assets, palette, script,
  boot wiring, update allow lists and the initrd refresh
- `scripts/smoke-boot-screen.sh` - QEMU BIOS/UEFI fallback and screenshot check
- `doc/boot-screen-verification/` - QEMU screenshots

Plymouth was already installed (`plymouth`, `plymouth-x11`, `plymouth-themes`,
and `desktop-base` for the old theme). Plymouth's Debian initramfs hook copies
the selected theme and its plugin into the initrd, so the same theme covers the
initramfs, the root filesystem, the live ISO, the installer and Celestial
Recovery.

## Live ISO and installed system

- **Live ISO (BIOS and UEFI):** `auto/config` already has `splash` on
  `--bootappend-live`. The layered build refreshes the live initrd (it runs
  `prepare_initrd` on a reflink copy of the base tree, with the theme and
  `plymouthd.conf` and `plymouthd.defaults` overlaid) when `splash_key`
  changes, and also when a fresh `--make-base` runs. The ISO's GRUB entries are generated from the same
  append line, so the live entry, French live entry, **Install Celestial
  (Calamares)** and **Celestial Recovery** all show the Celestial boot screen.
- **Installed system:** the theme and `plymouthd.conf` are in the 50-celestial
  layer. Calamares' initramfs job rebuilds the target initrd, so the installed
  system boots the same theme. `99-celestial-splash.cfg` adds `splash` and
  removes `quiet` from the normal kernel command line.
- **Boot entries:** the normal installed entry, the snapshot submenu entries
  and **Celestial (last good snapshot)** carry `splash` without `quiet`.
  **Celestial Recovery** boots the live kernel/initrd from `@recovery` with
  `splash`; `plymouth-quit.service` runs at `multi-user.target` and releases
  the display before the recovery screen starts. **Celestial (safe mode)**
  strips `splash` and `quiet` and uses `nomodeset` and `multi-user.target`, so
  it stays a plain text troubleshooting boot on purpose.
- **Shutdown and reboot:** the same Celestial splash shows on poweroff, halt
  and reboot, with `Shutting down` or `Restarting` instead of `Starting up`.
  Press **L** to see the shutdown/reboot log inside the Celestial screen, and
  **L** again for the dots. The crash screen keeps its own framebuffer screen
  and `POST`/`Esc` keys (the crash kernel runs with `quiet` and does not use
  Plymouth).
- **Halt (safe-to-turn-off screen with restart hint):** halt first shows the
  normal `Shutting down` splash. The `plymouth-halt` drop-in writes
  `/run/celestial/plymouth-halt` before Plymouth starts; then, at the very end
  of shutdown, `celestial-halt-screen.service` runs the helper with
  `--halt-screen`. After one second it sends `@chalt` to the theme; the theme
  hides the subtitle and spinner and draws
  `It is now safe to turn off your computer.` centred in Celestial amber
  (`#f2d44c`, from the crash screen), with a smaller, muted second line below
  it: `Press Ctrl+Alt+Delete to restart.` (`#93a0ae`, Noto Sans 16, the NT
  style hint; no clickable button). The Celestial background, logo, title,
  blue bar and divider stay. After one more second the helper calls `sync`
  and keeps the unit running (`TimeoutStartSec=infinity`), so systemd stays
  at the end of the halt transaction after all other units, mounts and
  filesystems have stopped. A kernel halt would run `device_shutdown` and DRM
  drivers call `drm_atomic_helper_shutdown()`, which turns the display off, so
  the final frame would be cleared. **Ctrl+Alt+Delete** restarts the machine
  through systemd's default path: the kernel sends SIGINT to PID 1 (systemd is
  still running), systemd starts `ctrl-alt-del.target` (an alias of
  `reboot.target`), and the machine reboots cleanly with all filesystems
  already synced and stopped, back into the Celestial boot screen. Plymouth
  leaves the active VT keyboard in `K_OFF`, where the kernel suppresses
  Ctrl+Alt+Delete, so the halt helper first switches the active console back
  to Unicode keyboard mode with `kbd_mode -f -u`; no extra hook or unit is
  needed, and the repo does not mask `ctrl-alt-del.target` or change the
  Ctrl+Alt+Delete burst action. **L** still toggles the log over
  both lines, and Esc still opens Plymouth's details view; the helper resends
  `@chalt` every second, and the theme ignores repeats once the halt screen
  is up, so leaving the details view restores the halt screen without
  resetting the log toggle. Poweroff and reboot
  never set the flag, so they do not show this screen. Plymouth is not told
  to quit or clear the splash.

## Plain text fallback

- Plymouth has its own fallback: if the default graphical splash cannot start,
  `plymouthd` shows its text splash, and if that cannot start it shows its
  built-in splash. **Esc** toggles Plymouth's text/details view at any time,
  including while the Celestial theme is shown.
- The kernel command line no longer uses `quiet`, so if Plymouth cannot start
  at all (for example `plymouth.enable=0`, no usable framebuffer/mode, or a
  broken theme/plugin) the normal kernel and systemd plain text boot messages
  are visible on the console. It never stays black.
- Safe mode (`nomodeset`, no splash) always shows the plain text console.

## Existing 5.2.2 systems

The theme folder, `etc/plymouth/plymouthd.conf`,
`usr/share/plymouth/plymouthd.defaults`, the log helper and its systemd unit
and drop-ins are Celestial-owned and allowed by both update paths
(`celestial-iso-update` and `celestial-component-apply`). Update from a newer ISO with **Troubleshoot ->
Update from ISO** or `sudo celestial-iso-update apply --yes`, then run:

```bash
sudo update-initramfs -u -k all
sudo update-grub
```

The first command puts the theme into the installed initrd; the second writes
the `splash` kernel command line and the updated snapshot/recovery entries. No
new package, subvolume or `fstab` change is needed. Celestial Recovery ->
**Repair the boot loader** runs `update-grub` and `update-initramfs` too.
Installed snapshots made before the update keep their old initrd and old
`plymouthd.conf`; new snapshots and the normal system use the Celestial screen.

## Tests

```bash
bash tests/test-plymouth-theme.sh
```

The test checks the theme files and size, PNG dimensions and palette, the
Plymouth config and script, that the boot/shutdown/reboot subtitles differ and
name **L**, that the script chooses them with `Plymouth.GetMode()`, that the
log view starts hidden, toggles on L/l, reads `@clog|` rows from update status
and draws them with `Image.Text` from the refresh callback (not from the key
callback), that Pango is warmed up and the root filesystem has the Plymouth
font links, the log helper and its systemd unit/drop-ins (no key watcher),
the halt flag drop-in, the `@chalt` status and final screen script code
(including the `It is now safe to turn off your computer.` message and the
smaller `Press Ctrl+Alt+Delete to restart.` hint), the
`celestial-halt-screen.service` unit and its `halt.target` enablement, that
`ctrl-alt-del.target` is left to systemd and the halt helper resends `@chalt`,
`Theme=celestial`, the live append (`splash`, no `quiet`), the installed drop-in, the snapshot and recovery entries, that safe
mode stays text, the layered-build initrd refresh, and the update allow lists.

## QEMU verification

```bash
scripts/smoke-boot-screen.sh --iso iso/celestial-5.3.0-rootless-amd64-test.iso
```

The script boots the test ISO in QEMU with SeaBIOS and OVMF, catches the boot
screen by its palette/layout, presses Escape for the text view, and boots the
kernel/initrd with `plymouth.enable=0` for the plain text fallback. Screenshots
are in `doc/boot-screen-verification/`:

- `boot-bios.png` - BIOS boot screen after the GRUB menu
- `boot-text-toggle-bios.png` - the same boot after Esc (text/details view)
- `boot-uefi.png` - UEFI boot screen
- `boot-fallback.png` - plain text console fallback (`plymouth.enable=0`)

Last run on the test ISO (`celestial-5.2.2-rootless-amd64-test.iso`): all
checks passed. SeaBIOS and OVMF both showed the Celestial boot screen at
1280x800 with the blue top bar, logo, title, divider and animated spinner;
Esc showed the real kernel/systemd boot log in Plymouth's details view;
`plymouth.enable=0`
showed the plain text boot console, not a black screen.

The in-theme log toggle was tested in QEMU with a scratch copy of the test ISO
in `/var/tmp` (updated theme script in the initrd, updated helper, systemd
units, drop-ins and font links in the live layer). Results:

- Boot: the Celestial screen with the animated dots appeared and the live
  subtitle showed `Starting up · L: boot messages`. Pressing `L` hid the dots
  and showed the wrapped live log rows inside the Celestial frame, below the
  header and without overlap; the newest lines were at the bottom. Further
  lines arrived while the log stayed open. Pressing `L` again hid the log and
  restored the animated dots.
- Shutdown: after ACPI poweroff the same screen showed
  `Shutting down · L: boot messages`; the helper started by the
  `plymouth-poweroff` drop-in fed the shutdown log. Pressing `L` showed the
  shutdown messages (unmounts, stopped services, `shutdown.target`,
  `final.target`) inside the Celestial frame; pressing `L` again restored the
  dots. The scratch layer used a scratch-only `ExecStartPost=/bin/sleep 8` on
  `plymouth-poweroff.service` so the short ACPI poweroff stayed on screen long
  enough to capture the screenshots.
- Screenshots are kept in `/var/tmp/celestial-log-test/shots-new4/` (boot:
  `pre.png`, `after1.png`, `after2.png`, `after3.png`) and
  `/var/tmp/celestial-log-test/shots-shutdown2/` (shutdown:
  `shutdown-dots.png`, `log-shutdown-2.png`, `shutdown-back.png`).

The safe-to-turn-off halt screen and the poweroff path were tested in QEMU
with scratch injected copies of the test ISO in `/var/tmp/celestial-halt-test`:

- **Halt:** a scratch-only `celestial-test-halt.service` ran `systemctl halt`
  after boot. The boot screen appeared, then the `Shutting down` splash, then
  the centred amber `It is now safe to turn off your computer.` screen while
  QEMU kept running. After 100 seconds the screen was unchanged (0 changed
  pixels). Pressing **L** showed the log over the message and pressing **L**
  again restored the message; Esc opened Plymouth's details view and Esc
  returned. Screenshots: `/var/tmp/celestial-halt-test/shots-halt-long/`
  (`boot.png`, `shutdown-shuttingdown.png`, `halt.png`, `halt-stay.png`,
  `halt-log.png`, `halt-back.png`, `halt-esc.png`, `halt-esc-back.png`).
- **Poweroff:** without the scratch halt timer and with the ACPI power button
  pressed after the desktop appeared, the `Shutting down` splash showed, no
  safe-to-turn-off screen appeared, and QEMU powered off. Screenshots:
  `/var/tmp/celestial-halt-test/shots-poweroff2/` (`boot.png`,
  `shutdown-shuttingdown.png`).

The halt screen with the Ctrl+Alt+Delete restart hint was tested in QEMU with
scratch injected copies of the test ISO in `/var/tmp/celestial-cad-test`
(`injected.iso` with the scratch halt timer, `injected-pw.iso` without it):

- **Halt screen and hint:** the boot screen appeared, then the `Shutting down`
  splash, then the amber `It is now safe to turn off your computer.` message
  with the smaller muted `Press Ctrl+Alt+Delete to restart.` line below it.
  OCR read both lines. The screen stayed unchanged until the next key. **L**
  hid the message and hint and showed the log; **L** again restored both.
  **Esc** opened Plymouth's details view; **Esc** returned to the halt screen
  with the message and hint (the helper resends `@chalt` every second, so the
  reloaded theme restores the halt screen).
- **Ctrl+Alt+Delete restart:** QMP `input-send-event` sent Ctrl+Alt+Delete on
  the halt screen. The machine left the Celestial screen (reset/boot), came
  back to the `Starting up` Celestial boot screen, and then the scratch halt
  timer halted it again; the halt screen with the hint appeared again. No
  clickable button or extra hook is used: systemd's standard
  `ctrl-alt-del.target` path does the reboot. Screenshots:
  `/var/tmp/celestial-cad-test/shots-cad/` (`boot.png`, `halt.png`,
  `halt-stay.png`, `halt-log.png`, `halt-back.png`, `halt-esc.png`,
  `halt-esc-back.png`, `reboot-reset.png`, `reboot-boot.png`,
  `halt-after-reboot.png`).
- **Poweroff unchanged:** with the ACPI power button after the desktop
  appeared, the `Shutting down` splash showed, no safe-to-turn-off screen or
  hint appeared, and QEMU powered off. Screenshots:
  `/var/tmp/celestial-cad-test/shots-poweroff/` (`boot.png`,
  `shutdown-shuttingdown.png`).

## Limits

- The spinner and boot screen are drawn by Plymouth on the graphical console.
  If a `console=` option such as `console=ttyS0` is added, Plymouth selects its
  text/details display instead of the graphical splash; the default ISO and
  installed boot command line have no such option.
- On halt, Ctrl+Alt+Delete starts systemd's normal reboot. Because the halt
  transaction has already stopped Plymouth's halt/reboot splash setup, the
  reboot shows a short black screen instead of the `Restarting` splash before
  GRUB and the Celestial boot screen. The reboot itself is systemd's standard
  path with all filesystems already unmounted or read-only.
- `Esc` is still `plymouthd`'s built-in details toggle: it switches to the
  plain text details plugin and back. Plymouth 24.004.60 hard-codes that in
  the daemon, so the theme cannot claim Escape; the in-theme log toggle uses
  **L** instead. The built-in details view remains the fallback.
- The update-status protocol carries at most 254 bytes per message, so the
  helper wraps lines to 112 characters and sends 24 rows in separate messages.
  The log shows the last 24 wrapped lines of the current boot/shutdown journal,
  refreshed once a second while `plymouthd` is running.
- `Image.Text` uses Pango and the initrd fontconfig setup. The theme warms
  Pango at startup and the root filesystem carries the `Plymouth.ttf` and
  `Plymouth-monospace.ttf` links so text still renders after the root switch.
  If the root font files are removed or replaced, the log rows can fall back
  to hex boxes.
- Celestial snapshots created before the theme was installed keep the old
  initrd and old Plymouth theme until they are replaced by a new snapshot.
- Safe mode is deliberately plain text (`nomodeset`, no splash); this is the
  troubleshooting fallback, not the graphical screen.
- The crash screen is separate and unchanged; it does not use Plymouth.
- A true kernel halt calls `device_shutdown()`, and modern DRM drivers call
  `drm_atomic_helper_shutdown()`, which turns the display off and clears the
  last frame. To keep the safe-to-turn-off screen visible,
  `celestial-halt-screen.service` (with `TimeoutStartSec=infinity`) stays
  active after `sync`: systemd holds at the end of the halt transaction with
  all other units stopped and filesystems synced, but the kernel's halt path
  is not entered. The machine is quiescent and can be turned off; the CPU is
  not put into the kernel's halted state.
- QEMU screenshots use the ISO's default VGA resolution; the layout scales
  with the screen width and height.
