# Celestial GRUB theme

Celestial ships a GRUB 2 theme for the live ISO boot menu and for the installed
system's GRUB menu. It uses the same palette, logo and Noto Sans font as the
SDDM login theme, boot splash, Calamares branding, Celestial Recovery UI and
crash screen.

## What it looks like

- Dark Celestial background (`#14181d`) with a thin Celestial blue (`#4040d9`)
  bar across the top and a divider under the header.
- The Celestial moon-and-star logo at the top left, with the title
  `Celestial Linux 5.3.1 (Debian 13.8)` in Noto Sans Bold 32 and the subtitle
  `Boot menu · Choose what to start` in Noto Sans Regular 16.
- A dark panel (`#1a2027`, border `#33404e`) holding the boot entries in Noto
  Sans Bold 22. Normal entries are `#cfd8e3`; the selected entry is white on a
  dark blue (`#283082`) bar with a 2 px yellow (`#f2d44c`) outline, matching
  the crash screen's selected option.
- A footer hint (`Up/Down: select · Enter: boot · E: edit`) and a timeout
  progress bar with a dark track (`#232a33`) and Celestial blue fill
  (`#5c5cee`) showing GRUB's countdown text.
- Layout uses percentages and a 1920x1080 background, so it scales to
  1920x1080, 1366x768, 1024x768 and 800x600. Long labels stay on one line and
  are clipped at the panel edge; extra entries scroll with the arrow keys.

## Files

- `config/bootloaders/grub-pc/live-theme/` - theme used by the live ISO boot
  menu (`/boot/grub/live-theme/` on the ISO and in the binary tree)
- `config/includes.chroot/usr/share/grub/themes/celestial/` - identical copy
  installed at `/usr/share/grub/themes/celestial/`
- `config/bootloaders/grub-pc/grub.cfg` - live ISO menu with the guarded theme
  preamble and the normal, installer, Celestial Recovery and advanced entries
- `config/includes.chroot/etc/default/grub.d/99-celestial-theme.cfg` -
  installed-system drop-in that sets `GRUB_THEME`
- `scripts/gen-grub-theme.py` - regenerates the PNG assets and PF2 fonts
- `scripts/prepare-calamares.sh` - binary pass copies the live theme, syncs
  the version in `theme.txt` and installs the guarded `grub.cfg` preamble
- `tests/test-grub-theme.sh` - unit test for assets, theme layout, fallback
  guards, update allow lists and the `prepare-calamares` binary pass
- `doc/grub-theme-verification/` - QEMU screenshots

Each theme folder is about 45 KiB: `background.png` (1920x1080, ~10 KiB),
`logo.png` (64x64), nine-slice `select_*`, `progress_bar_*` and
`progress_highlight_*` PNGs, three PF2 fonts (Noto Sans Bold 32, Bold 22,
Regular 16) and `theme.txt`. The font covers Latin text (ASCII, Latin-1,
dashes, quotes, bullet and ellipsis); other scripts fall back to GRUB's
`unicode.pf2` for menu text.

## Live ISO

`config/bootloaders/grub-pc/grub.cfg` sets plain console colors first, then
loads the theme only when every step succeeds:

1. `$prefix/unicode.pf2` exists and loads;
2. the theme folder exists (`$prefix/live-theme`, else
   `/boot/grub/live-theme`);
3. `NotoSans-Bold-22.pf2` loads (the other two fonts load after it);
4. `png`, `gfxterm`, `terminal_output gfxterm` and `gfxmenu` all succeed;
5. `background.png` exists.

Only then does it run `set theme=$celestial_theme/theme.txt`. If any step
fails, GRUB keeps the plain text menu. `scripts/prepare-calamares.sh binary`
copies the theme into `binary/boot/grub/live-theme/`, syncs the version from
`.disk/info`, replaces the old `grub.cfg` preamble with the guarded one and
asserts the result. `scripts/build-iso-rootless.sh` also syncs the version in
the binary theme. `scripts/build-iso-layers.sh` brands `.disk/info`, the boot
menus and `theme.txt` with the Makefile version before it calls
`prepare-calamares.sh`, so layered test and release ISOs show the right
version.

## Installed system

`/etc/default/grub.d/99-celestial-theme.cfg` sets
`GRUB_THEME="/usr/share/grub/themes/celestial/theme.txt"` only when both
`theme.txt` and `background.png` exist. It does not touch `GRUB_TERMINAL`.
Debian's `00_header` loads every `*.pf2` in the theme folder, loads `png` when
the folder has PNG files, and skips the theme if `gfxterm` or the font fails,
so the menu stays usable as text. If `GRUB_TERMINAL=console` is set, GRUB
keeps the text menu.

### Existing 5.2.2 systems

The theme files are Celestial-owned and allowed by both update paths
(`celestial-iso-update` and `celestial-component-apply`):

- `/usr/share/grub/themes/celestial/` (all theme files)
- `/etc/default/grub.d/99-celestial-theme.cfg`

Update from a newer ISO with **Troubleshoot -> Update from ISO** or
`sudo celestial-iso-update apply --yes` (or apply a component containing these
files), then run `sudo update-grub` once (or use Celestial Recovery ->
**Repair the boot loader**) so `/boot/grub/grub.cfg` picks up the theme. No
new package, subvolume or `fstab` change is needed.

## Tests

```bash
bash tests/test-grub-theme.sh
```

The test checks both theme folders are identical and small, PNG dimensions and
palette, that every image pattern and font name in `theme.txt` resolves, that
percentages are integers (GRUB rejects decimal percentages), the live
`grub.cfg` guards and entries, the installed drop-in, the update allow lists,
and a `prepare-calamares.sh binary` run on a fake binary tree.

## QEMU verification

GRUB was booted under OVMF in QEMU with the generated theme and a menu
containing normal boot, Celestial Recovery, the last good snapshot entry, a
long snapshot label, submenus, Windows Boot Manager and UEFI Firmware
Settings. Screenshots are in `doc/grub-theme-verification/`:

- `live-1920x1080.png` - live ISO menu at 1920x1080
- `installed-1360x768.png` - installed-style menu at 1360x768
- `installed-1024x768.png` - installed-style menu at 1024x768
- `installed-1024x768-scrolled.png` - the same menu after scrolling to the
  last entry
- `fallback-no-font.png` - plain text menu when the theme font is missing
- `fallback-bad-theme-after-key.png` - text menu after GRUB reports a broken
  theme file and the user presses a key

Test ISO build (2026-12-18): `scripts/build-iso-fast.sh --test` built
`iso/celestial-5.2.2-rootless-amd64-test.iso` with the theme in
`boot/grub/live-theme/`, the guarded `grub.cfg` and `.disk/info` version
5.2.2. The ISO booted under OVMF in QEMU and showed the live menu with the
theme, the 5.2.2 title and the Live system, Install Celestial and Celestial
Recovery entries (`live-iso-800x600.png`). For the installed-system check, an
existing installed Celestial disk was booted, the theme folder and
`/etc/default/grub.d/99-celestial-theme.cfg` were copied into it, and
`update-grub` exited 0 with `Found theme:
/usr/share/grub/themes/celestial/theme.txt`; the generated
`/boot/grub/grub.cfg` loaded the three Noto Sans fonts from the theme folder,
ran `insmod png` and set the theme path. On the next normal boot, the
installed GRUB menu showed the Celestial theme
(`installed-after-update-grub-800x600.png`).
## Limits

- QEMU's OVMF/stdvga firmware reports 1360x768 when GRUB asks for 1366x768 and
  the screendump is garbled at that width, so the 1366x768 layout was checked
  at 1360x768 (same 16:9 proportions and percentage layout) plus the
  1920x1080 and 1024x768 captures. The theme uses percentages, so 1366x768
  uses the same layout.
- Long labels do not wrap; they are clipped at the right edge of the panel.
- The theme font covers Latin text only; other scripts use GRUB's
  `unicode.pf2` for menu text.
- A missing theme file or missing font falls back to the text menu directly.
  A theme file that exists but is syntactically broken makes GRUB print an
  error and wait for a key, then show the text menu.
- The installed theme needs `sudo update-grub` after the update files are
  copied; the ISO update tool does not rewrite `/boot/grub/grub.cfg`.
