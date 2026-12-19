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
  `Starting up · Esc: boot messages` in Noto Sans Regular 16 (`#93a0ae`).
  On poweroff/halt the subtitle says `Shutting down · Esc: boot messages`, and
  on reboot it says `Restarting · Esc: boot messages`; the theme picks it from
  `Plymouth.GetMode()`.
- A small, calm spinner in the middle: twelve 8x8 dots in a ring at 20 fps,
  light Celestial blue (`#5c5cee`), one bright head with a fading trail. It
  does not delay boot or wait for an animation to finish.
- No boot log text by default. Press **Esc** to show the real kernel and
  systemd boot log in Plymouth's built-in details view; press **Esc** again to
  go back to the Celestial screen. Plymouth keeps control of the display and
  does not switch to a plain text terminal (TTY). The Celestial script leaves
  Escape to Plymouth's built-in handler.
- The whole theme is about 11 KiB: one 64x64 logo, the pre-rendered title and
  subtitle, one 8x8 dot and two 1-pixel solid strips scaled at runtime. It
  needs no new package.

## Files

- `config/includes.chroot/usr/share/plymouth/themes/celestial/` - the theme:
  `celestial.plymouth` (Plymouth `script` plugin), `celestial.script` and the
  PNG assets
- `config/includes.chroot/etc/plymouth/plymouthd.conf` and
  `config/includes.chroot/usr/share/plymouth/plymouthd.defaults` - select
  `Theme=celestial` (was Debian's `ceratopsian`); the initrd plymouth hook
  uses both files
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
  Press **Esc** to see the shutdown/reboot log in Plymouth's details view. The
  crash screen keeps its own framebuffer screen and `POST`/`Esc` keys (the
  crash kernel runs with `quiet` and does not use Plymouth).

## Plain text fallback

- Plymouth has its own fallback: if the default graphical splash cannot start,
  `plymouthd` shows its text splash, and if that cannot start it shows its
  built-in splash. **Esc** toggles the text/details view at any time.
- The kernel command line no longer uses `quiet`, so if Plymouth cannot start
  at all (for example `plymouth.enable=0`, no usable framebuffer/mode, or a
  broken theme/plugin) the normal kernel and systemd plain text boot messages
  are visible on the console. It never stays black.
- Safe mode (`nomodeset`, no splash) always shows the plain text console.

## Existing 5.2.2 systems

The theme folder, `etc/plymouth/plymouthd.conf` and
`usr/share/plymouth/plymouthd.defaults` are Celestial-owned and
allowed by both update paths (`celestial-iso-update` and
`celestial-component-apply`). Update from a newer ISO with **Troubleshoot ->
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
Plymouth config and script, that the boot/shutdown/reboot subtitles differ,
that the script chooses them with `Plymouth.GetMode()`, that the script draws
no log text and leaves Escape to Plymouth, `Theme=celestial`,
the live append (`splash`, no `quiet`), the installed drop-in, the snapshot and
recovery entries, that safe mode stays text, the layered-build initrd refresh,
and the update allow lists.

## QEMU verification

```bash
scripts/smoke-boot-screen.sh --iso iso/celestial-5.2.2-rootless-amd64-test.iso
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

## Limits

- The spinner and boot screen are drawn by Plymouth on the graphical console.
  If a `console=` option such as `console=ttyS0` is added, Plymouth selects its
  text/details display instead of the graphical splash; the default ISO and
  installed boot command line have no such option.
- `Esc` (Plymouth's built-in details view, inside Plymouth) and the text
  fallback are Plymouth's built-in handlers; the Celestial script theme does
  not print status/log text itself.
- Celestial snapshots created before the theme was installed keep the old
  initrd and old Plymouth theme until they are replaced by a new snapshot.
- Safe mode is deliberately plain text (`nomodeset`, no splash); this is the
  troubleshooting fallback, not the graphical screen.
- The crash screen is separate and unchanged; it does not use Plymouth.
- QEMU screenshots use the ISO's default VGA resolution; the layout scales
  with the screen width and height.
