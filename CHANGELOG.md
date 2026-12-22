# Change Log

All notable changes to this project will be documented in this file.  
The format is based on [Keep a Changelog](http://keepachangelog.com/).

## [v5.3.1] - 2026-12-22

Celestial 5.3.1 is a bug-fix and feature release on top of 5.3.0.

### Added

* desktop: the installed desktop defaults to KDE Plasma Wayland with XWayland off; Plasma X11 stays selectable at login. The SDDM greeter runs on Wayland with KWin and layer-shell.
* initramfs: the installed system builds its initramfs with dracut and zstd; the ISO ships the dracut packages offline in `/usr/share/celestial/install-packages`.
* hibernation: the dracut module finds the resume target on its own, and Fast Startup provisions the swap file and resume configuration during the install.
* boot screen: the boot log is fed from the initramfs and redrawn when **L** is pressed; Plymouth starts after the DRM device is ready; the dracut initrd includes the Pango label plugin and fonts.
* crash screen: saved crash initrd preload cache and early crash counter in the dracut initramfs.
* recovery: explicit `btrfs check --repair` with typed confirmation, damaged snapshot and root detection, a cross-boot ISO update journal, source checksum verification, and a display guard with a disk-full screen.
* hub: the window fits small work areas at 150% and 200% scaling, and admin actions show clear authentication errors.
* update: pre-update snapshot ordering and retention, update without needing extra free space, and component updates validate manifest names, versions and checksums.

### Fixed

* fast startup/hibernate: resume runs before Plymouth, cold-boot when a pending image waits and the initramfs was rebuilt, refusal on too little RAM or a stale/unreadable image, human sessions log out without killing the SDDM greeter, and safe-mode/snapshot entries disable hibernation resume.
* snapshots/rollback: pair each kernel with its own initrd in GRUB and boot guard, keep `@` until the new root exists, clean stale safety copies, recover interrupted rollbacks, reject partial snapshots and empty kernels/initrds, and mask SDDM on snapshot boot.
* recovery/repair: find and restore a damaged installed root, refuse bootloader repair without a usable kernel, keep chroot tools away from a missing per-user `TMPDIR`, block keys while a task runs, and serialize mounts and disk scans.
* installer: drop the duplicate apt `sources.list` and `debian_chroot` marker, and keep the Calamares session log when an install job fails.
* update/refresh: keep custom `grub.d` kernel options and the Fast Startup swap line, recover interrupted component applies, and serialize manual and automatic actions with a lock.
* desktop: Wayland session fixes for X11-only Plasma helpers and the Oxygen splash, Hub helper streaming and closed-Hub handling, lock screen password box and errors, and `bumblebeed` starts only on Nvidia hardware.
* halt screen: restore keyboard mode for Ctrl+Alt+Delete with the serial test console.
* build: install zstd and gpgv in the rootless installer tree and verify zstd-compressed initrd members.

### Tested in QEMU

* 5.3.1 release ISO: SeaBIOS and UEFI (OVMF) boot show the Celestial boot screen; Escape toggles the text/details view; the plain text fallback works with `plymouth.enable=0`.
* 5.3.1 release ISO live boot reaches the Plasma desktop; the removals check (11 checks), the admin check (setuid/setgid modes, passwordless sudo, document portal) and the two-minute load and session test passed (`smoke: OK, all checks passed`).
* 20/20 host test scripts passed after the version bump; `check-stacked-set.sh` passed (7 layers, patched initrd, ordered unpackfs, ten gates).

### Not tested in QEMU

* Full Calamares install and installed system from the 5.3.1 release ISO.
* Hibernation/Fast Startup resume, crash screen, Restart options, Recovery mode and halt/poweroff on the 5.3.1 release ISO.

## [v5.3.0] - 2026-12-19

Celestial 5.3.0 is a feature release on top of 5.2.2.

### Added

* desktop: Celestial Hub for updates, snapshots and recovery.
* boot: Celestial GRUB theme for live and installed menus.
* boot: Celestial Plymouth splash theme with **L** toggling the live boot log inside the Celestial frame.
* boot: GRUB entry to boot the last good snapshot.
* installer: Calamares dark left pane and **Update existing system** note page that points to the ISO update path.
* update: **Update Celestial from this ISO** boot-menu entry and **Update Celestial from ISO** live desktop/application entries, with CD/DVD and mounted-ISO wording.
* recovery: read-only system health report, Refresh Celestial, and ISO update from a newer Celestial ISO.
* halt: amber **It is now safe to turn off your computer.** screen with the **Press Ctrl+Alt+Delete to restart.** hint.

### Fixed

* boot: the Plymouth shutdown screen now shows the correct **Shutting down** and **Restarting** labels.
* desktop: fixed Celestial Hub confirm/cancel buttons and restored KWin window buttons.
* installer: fixed the Calamares left pane colors and selection style.
* update/recovery: fixed CD/DVD wording and Refresh Celestial from the installed recovery environment (SquashFS refresh).
* build: installed kernel, refresh TMPDIR and AppArmor profiles.

### Tested in QEMU

* 5.3.0 release ISO: BIOS boot reaches the Plasma live desktop; **L** shows the boot log inside the Celestial frame; halt shows the amber safe-to-turn-off screen with the Ctrl+Alt+Delete hint; Ctrl+Alt+Delete restarts to the Celestial boot screen; poweroff shows the **Shutting down** splash and powers off cleanly.
* 5.2.2 test ISO smoke test: 28 checks passed.

### Not tested in QEMU

* Full Calamares install and installed system from the 5.3.0 release ISO.
* Recovery mode, Fast Startup, crash screen and Restart options on the 5.3.0 release ISO.

### Notes

* The 5.2.1 release remains marked DO-NOT-USE; use 5.3.0 or 5.2.2.

## [v5.2.2] - 2026-12-18

Celestial 5.2.2 is a bug-fix release on top of 5.2.

### Fixed

* live boot: the seven stacked SquashFS layers now mount. The stacked overlay patch built each lowerdir path with a trailing slash, which the 6.12 kernel overlayfs rejected with EINVAL, so the live boot panicked on `/root`.

### Changes since v5.2

* boot: safe mode now masks recovery so `getty@tty1` starts
* recovery: Recovery Mode terminals and the cursor display work correctly
* fast startup: repeated Fast Startup use works reliably
* crash screen: the sysrq crash screen matches the Crash Screen Command design and labels the Esc button `Restart now`
* recovery: a cancelled reinstall is detected and returns to Recovery Options
* build: the release ISO uses stacked SquashFS layers, a reusable cached tool image and the component updater

### Tested in QEMU

* 5.2.2 release ISO: BIOS boot and UEFI (OVMF) boot both reach the Plasma live desktop.
* The live boot mounts all seven stacked layers (`00-base` through `60-state`).

### Not tested in QEMU

* The Calamares install and the installed system from the 5.2.2 ISO.
* Recovery mode, Fast Startup, crash screen and Restart options on the 5.2.2 ISO.

## [v5.2.1] - 2026-12-18

Celestial 5.2.1 is a bug-fix and build-system release on top of 5.2.

### Fixed

* boot: safe mode now masks recovery so `getty@tty1` starts
* recovery: Recovery Mode terminals and the cursor display work correctly
* fast startup: repeated Fast Startup use works reliably
* crash screen: the sysrq crash screen matches the Crash Screen Command design and labels the Esc button `Restart now`
* recovery: a cancelled reinstall is detected and returns to Recovery Options

### Changed

* build: the release ISO uses stacked SquashFS layers, a reusable cached tool image and the component updater

### Notes

* The 5.2.1 ISO has not been boot-tested in QEMU yet.

## [v5.1] - 2026-12-16

### Added

* installer: the offline graphical Calamares installer replaces the Debian installer; the installed system is one Btrfs filesystem with separate subvolumes, snapper snapshots and a snapshot rollback tool
* recovery: the graphical Celestial Recovery mode, with its boot menu entry, repair helpers and guide
* build: the rootless build path (`scripts/build-iso-rootless.sh`) builds the image without root and without live-build, from a reference ISO
* build: the fast build path (`scripts/build-iso-fast.sh`) packs a base image once and rebuilds only the changed layer
* build: six gates run on the sealed image: special modes, package manifest, image hygiene, desktop entries, fast startup and recovery mode

### Changed

* iso: the live image SquashFS uses zstd level 15 at a 1 MiB block, and the release ISO is 2,113,929,216 bytes (1.97 GiB)
* docs: record the zstd level 15 build sizes, times and verification results

## [v5.0.0] - UNRELEASED

### Changed

* rebase on [Debian 13.8 "trixie"](https://www.debian.org/releases/trixie/)
* desktop: replace the XFCE/LightDM session (and the out-of-tree `cosmic-epoch` package) with [KDE Plasma 6](https://kde.org/plasma-desktop/) 6.3.6 and SDDM
  * Plasma Wayland session by default, Plasma X11 session available
  * KDE applications: Dolphin, Konsole, Kate, Ark, Spectacle, Gwenview
  * KDE screen locker (`kde-config-screenlocker`) and Powerdevil replace light-locker and xfce4-power-manager
  * Breeze Plasma/GTK/icon styling replaces Papirus and Yaru
  * the Celestial wallpaper is installed as a Plasma wallpaper package for Plasma and SDDM
* iso: publisher, volume label, boot menu titles and release artifacts are branded `Celestial Linux 5.0.0`; ISO images are named `celestial-<version>-debian-trixie-amd64.iso`
* apt: drop `trixie-proposed-updates` from the live system and ISO sources
* build: create `config/packages.chroot/` idempotently, and stop `make download_extra` from deleting it
* build: rename the root-permissions hook so live-build actually runs it (`chmod 0775 /`)
* build: `LAST_TAG` falls back to `CELESTIAL_VERSION` in clones without tags
* build: optional third-party downloads (extras) are reported and skipped instead of aborting the build
* build: `make sign_checksums` takes the signing key identity from `MAINTAINER_EMAIL`
* packages: drop the ~361 MiB of downloaded APT index files from the image (`/var/lib/apt/lists`); a live system regenerates them with `apt update`
* packages: `gdb` and `cpp`/`cpp-14` stay in the image because they are hard dependencies of the desktop (`plasma-workspace` Depends: `gdb`; `x11-xserver-utils`, a `plasma-workspace` dependency, Depends: `cpp`); purging either one removes `plasma-desktop` and `plasma-workspace`
* desktop: switch the default look-and-feel to Oxygen (`plasma-theme-oxygen`, `kde-style-oxygen-qt6`, `kwin-decoration-oxygen`, `oxygen-icon-theme`, `oxygencursors`, system defaults in `etc/xdg/`). Breeze remains installed because it is a hard dependency of `plasma-workspace`, `plasma-desktop`, `plasma-integration` and `sddm-theme-breeze`; removing it uninstalls the desktop
* desktop: keep the Celestial wallpaper with the Oxygen look-and-feel by adding it to Oxygen's `contents/defaults` (Oxygen ships no wallpaper of its own, which would otherwise fall back to Plasma's stock background)
* apps: add the ArtCraft Craft App Suite and the ArtCraft Launcher from ArtCraft's signed APT repository (`config/archives/artcraft.*`, Apache-2.0): PhotoCraft, LightCraft, VectorCraft, FigCraft, DesignCraft, FilmCraft, EffectCraft, AniCraft, TextureCraft, MaterialCraft, SoundCraft, WordCraft, DeckCraft, GridCraft, PdfCraft, CADCraft, Craft Anything
* packages: drop LibreOffice, Audacity and pdfchain, which the ArtCraft apps replace
* docs: add `APP-SUGGESTIONS.md`, a shortlist of ArtCraft-like open-source apps (nothing installed from it)
* docs: `doc/md/TODO.md` is a pointer list of upstream issue titles produced by `make update_todo` (`Makefile`), not a task list; the project's own task list is the local, untracked `TODO.md`
* audio: replace PulseAudio with PipeWire (`pipewire`, `pipewire-pulse`, `pipewire-alsa`, `pipewire-audio`, `wireplumber`). Plasma 6 uses PipeWire directly: with PulseAudio only, plasmashell retried kpipewire every 5 s, the media monitor and screen sharing failed, and `pulseaudio@autostart` failed at every login
* desktop: log the live session into **Plasma (X11)** by default (`sddm.conf.d/10-celestial.conf`). `kwin_wayland` aborts while allocating framebuffers on virtual-machine graphics (QEMU's `std` VGA), taking the whole session down — a black screen — as soon as a launcher popup opens; the X11 session is unaffected and "Plasma (Wayland)" stays selectable on the login screen
* desktop: ship `etc/systemd/system/celestial-default-session.service`, which rewrites the `Session=` line of `/etc/sddm.conf` before SDDM starts. `live-config`'s `0085-sddm` component regenerates that file on every boot and otherwise overrides the `sddm.conf.d/` drop-in above
* shutdown: set `LIVE_MEDIUM_EJECT_VERBOSE=false` in `etc/live/tools.conf`. `live-medium-eject` runs from `systemd-shutdown` and otherwise blocks on `read` from `/dev/console` waiting for ENTER after "Please remove the live-medium…", so every shutdown sat out `systemd-shutdown`'s 90 second timeout (measured 102 s from Shut Down to power-off); the medium is still ejected and synced, only the prompt is skipped
* boot: pre-seed the work the live system redid on every boot (`config/hooks/normal/9500-celestial-boot-preseed.hook.chroot`): compile the locales at build time so `live-config`'s `locale-gen` finds them (it was ~3 s), and build the linker cache followed by `touch /etc/.updated /var/.updated` so `ldconfig.service` (`ConditionNeedsUpdate=/etc`, ~4 s), `systemd-journal-catalog-update.service` (`ConditionNeedsUpdate=/var`, ~0.3 s) and `systemd-update-done.service` all skip. The hook is numbered to run last in the chroot stage, because the stamps are only meaningful while no later step adds or removes an entry in `/etc` or `/var`
* boot: mask `NetworkManager-wait-online.service` and `lvm2-monitor.service` (`etc/systemd/system/*.service -> /dev/null`). They cost 1.3 s on the boot critical chain and 0.9 s from `sysinit.target`, and neither is needed on a live desktop: NetworkManager still configures the network, and udev still activates LVM volumes
* printing: drop `cups-browsed` from `config/package-lists/office.list.chroot` instead of masking it. `cups-daemon` only recommends it, and it cannot discover printers without `avahi-daemon`, which the image does not ship, so masking it left a package in the image whose only unit was disabled. `cups`, `cups-client`, `system-config-printer` and the driver packages stay, so a printer can still be added by address
* boot: mask `atd.service` (`etc/systemd/system/atd.service -> /dev/null`). It was the only unit left failing at boot (`Failed to start atd.service - Deferred execution scheduler`): the immediate cause is not pinned down (`/usr/sbin/atd -f -d` starts and stays up on the unpacked rootfs), and it is moot on a live session: queued jobs would die with the overlay at shutdown, so carrying the daemon buys nothing
* boot: give the ISO's boot menu a 5 second timeout (`config/bootloaders/isolinux/isolinux.cfg`: `timeout 50`; `config/bootloaders/grub-pc/grub.cfg`: `set timeout=5`) instead of waiting for a keypress forever. It was `timeout 0` in the BIOS menu and no timeout at all in the UEFI menu, so the wait came before `systemd-analyze`'s clock even started, and a machine left alone never booted. Both menus now boot the live English entry on their own; the French entry is no longer marked `menu default`, because with a timeout two defaults leave the booted entry undefined. Measured on the sealed image: the menu counts down (`Automatic boot in 4 seconds...` to `1 second...`) with `Live (amd64) (English)` selected, `/live/vmlinuz` starts loading 5 s after the menu is drawn, and the session reaches the desktop with the Celestial wallpaper and Oxygen defaults without any input
* boot: measured in the guest on the same QEMU machine, `systemd-analyze`: 5.4 s kernel + 10.1 s userspace (was 6.2 s + 22.5 s), `graphical.target` after 9.8 s of userspace (was 21.6 s), `live-config.service` 5.5 s (was 9.8 s), `ldconfig.service` no longer runs; the remaining `live-config` time is mostly the live user creation (~3 s), which cannot be pre-seeded
* tools: add `try-celestial.sh`, which boots the built live image in QEMU (it unpacks the kernel and initrd from the ISO because the boot menu has no timeout, and falls back to the menu with `--menu`). It prefers `virtio-vga`, which Plasma's compositor handles reliably, and gives QEMU's `std` VGA 64 MiB of VRAM
* build: extend `.gitignore` with generated images/manifests, downloaded packages, local notes and credential patterns

### Security

* security: state the live-session privilege policy instead of inheriting it silently from `live-config`. Passwordless administration is a deliberate property of the medium, not of the distribution: `live-config` 11.0.5's `0040-sudo` writes `/etc/sudoers.d/live` (`user ALL=(ALL) NOPASSWD: ALL`, mode 0440, live user added to `sudo`) and `1080-policykit` writes `/usr/share/polkit-1/rules.d/sudo_on_live.rules` (`polkit.Result.YES` only when `subject.local && subject.active && subject.user === "user" && subject.isInGroup("sudo")`). Both files are generated in the running live session and are absent from the sealed image, so an installed system keeps Debian's `%sudo ALL=(ALL:ALL) ALL` and asks for a password, no other account gains anything, the root account stays locked (`passwd -S root` -> `L`), and the live user's password is the documented default `live` - on a medium whose owner can edit it at will, that password protects nothing the sudoers entry does not already grant. Verified in a booted 5.0.0 live session (2026-12-02): the live user's `sudo -n id` is `uid=0(root)`; a throwaway `probe` account gets `sudo: a password is required` (rc 1) and `pkcheck` denies `org.freedesktop.accounts.user-administration` (rc 2, `allow_active=auth_admin_keep`); the same `pkcheck` is authorized for the live user only in the desktop session (rc 0 for the `plasmashell` process, rc 2 from the inactive serial login), and `pkexec --disable-internal-agent id` inside `session-3.scope` prints `uid=0(root)` without a prompt. `pkexec` from the serial console still asks for the password; that is the rule's `subject.active` condition excluding a second, inactive session, not a broken rule.

### Removed

* packages: remove thunar, xfce4-terminal, engrampa, mousepad, papirus-icon-theme and yaru-theme-gtk
* packages: remove the cosmic-epoch `.deb` download requirement from the documentation

---------------------

## [v4.3.0](https://gitlab.com/nodiscc/debian-live-config/releases/tag/4.2.1) - UNRELEASED

### Added

* packages: system: add support for [flatpak](https://flathub.org/) software installation method
* firmware: add out-of-the-box support for some Broadcom wireless cards

### Changed

* system: replace [gnome-packagekit](https://packages.debian.org/trixie/gnome-packagekit) with [gnome-software](https://packages.debian.org/trixie/gnome-software) as main graphical package management/update tool
* utility: replace [file-roller](https://packages.debian.org/trixie/file-roller) with [engrampa](https://packages.debian.org/trixie/engrampa) as archive manager
* power management: replace [laptop-mode-tools](https://packages.debian.org/bookworm/laptop-mode-tools) with [tlp](https://packages.debian.org/bookworm/tlp)
* desktop/xfwm4: disable zooming with Alt+mouse wheel by default
* desktop/xfce4-panel: panel height to 32 px and enable the dark theme
* extras: update user.js to v0.13.0
  * Don't expire cookies when the browser is closed
  * Enable Global Privacy Control preference
  * Disable preloading of autocomplete URLs
  * No longer disable the built-in PDF viewer by default
  * Fix infinite loop on Cloudflare proection pages (turnstile)
* desktop: switch default theme to Yaru-blue
* desktop: use new "Ceratopsian" theme background by default
* build tools improvements

### Fixed

* fix ssh daemon startup failures
* fix gnome-calculator startup failures by disabling currency rates download
* desktop/xfwm4: fix/enable automatic tiling of windows when moved to the edge of the screen
* installer: fix question about `/etc/default/grub` interrupting unattended installation

### Removed

* packages: system: remove [localepurge](https://packages.debian.org/trixie/localepurge
* packages: system: remove [debsecan](https://packages.debian.org/trixie/debsecan)
* packages: system: remove [synaptic](https://packages.debian.org/trixie/synaptic)
* packages: audio/video: remove [libdvd-pkg](https://packages.debian.org/trixie/libdvd-pkg)
* packages: utility: remove [gcolor3](https://packages.debian.org/trixie/gcolor3) color picker (does not work)
* drop incomplete support for 32-bit builds

---------------------

## [v4.2.1](https://gitlab.com/nodiscc/debian-live-config/releases/tag/4.2.1) - 2025-02-26

### Fixed
- system/networking: fix inability to use Wi-Fi network adapters

### Changed

- upgrade all packages to latest versions

---------------------

## [v4.2.0](https://gitlab.com/nodiscc/debian-live-config/releases/tag/4.2.0) - 2024-12-17

### Added
- system: package management: add [command-not-found](https://packages.debian.org/bookworm/command-not-found)

### Removed
- office: remove [libreoffice-base](https://www.libreoffice.org/discover/base/) from the default installation
- audio/video: remove [OBS Studio](https://obsproject.com/) from the default installation
- network & internet: remove [Kiwix](https://wiki.kiwix.org/wiki/Main_Page) from the default installation
- system: remove gdebi graphical package installer

### Changed
- update all packages to latest versions, rebase on Debian 12.8.0
- system: firmware: only install firmware for network devices and CPU microcode by default
- network: install [keepassxc-browser](https://packages.debian.org/bookworm/webext-keepassxc-browser) Firefox extension from official Debian package instead of addons.mozilla.org
- firefox: user.js: enable WebRender GPU-based rendering by default (improve performance)
- skel: `bash_aliases`: `gss`: don't show repositories with status `ok`
- system: enable `non-free-firmware` repositories section during image build (but exclude large or rarely used non-free firmware from the binary image to keep the ISO image under 2GB)

---------------------


## [v4.1.0](https://gitlab.com/nodiscc/debian-live-config/releases/tag/4.1.0) - 2023-12-06

### Added
- packages: system/package management: add gnome-package-updater (`gpk-update-viewer`)
- system: add firmware for Realtek, Atheros, Broadcom and Intel Wi-Fi devices

### Removed
- network: remove [Pidgin](https://pidgin.im/) instant messaging client

### Changed
- update all packages to latest versions, rebase on Debian 12.2.0 [[1]](https://www.debian.org/News/2023/20230722) [[2]](https://www.debian.org/News/2023/20231007)
- grub: enable auto-detection of other Operating Systems (dual-boot configurations)
- firefox: update user.js to v0.9.0 (UI: replace the window title bar with the tabs bar)
- update documentation

---------------------

## [v4.0.0](https://gitlab.com/nodiscc/debian-live-config/releases/tag/4.0.0) - 2023-07-13

**Upgrade procedure:** Follow the official [Debian upgrade procedure](https://www.debian.org/releases/bookworm/amd64/release-notes/ch-upgrading.html), or backup your data, reinstall, and restore. Note: some changes will only take effect after creating a new user account. If upgrading without reinstalling, you will need to apply some of the changes below (notably add/remove packages) manually.

### Added
- config: add the [`non-free-firmware`](https://wiki.debian.org/Firmware) component to APT sources list
- packages: utility: add [alarm-clock-applet](https://packages.debian.org/bookworm/alarm-clock-applet)
- skel: bash: add an alias `gss` to show the status of git repositories under `~/GIT` using `mgitstatus`

### Changed
- rebase on [Debian 12 "Bookworm"](https://www.debian.org/releases/bookworm/)
- config: enable tap-to-click by default for all touchpads
- config: xfce4-panel: set clock panel plugin font to Roboto 9, set clock format to `HH:MM`
- config: autostart: disable alarm-clock-applet autostart
- config: remove catfish file search from Thunar custom actions and xfce4-whiskermenu favorites (Thunar file manager now has a native file search feature)
- config: xsettings: sync xfwm4 theme to GTK theme changes if possible
- config: use long date format to display dates in Thunar file manager
- config: remove pidgin from whiskermenu favorites
- config: remove custom wallpapers/backgrounds, use the new Debian 12 "Emerald" theme everywhere
- firefox: disable Mozilla VPN ads, re-enable WebGL full capability mode and extensions, display bookmarks toolbar by default, display separate search/location bars by default, disable Firefox studies (Shield), set the default search engine to DuckDuckGo instead of Google (update [user.js](https://gitlab.com/nodiscc/user.js) to v0.8.0)
- cleanup: packages: update package names to their Debian 12 names
- tests: update test tooling
- doc: update documentation

### Removed
- packages: system: remove [hddtemp](https://packages.debian.org/bullseye/hddtemp) - can be replaced with the `drivetemp` kernel module (`sudo modprobe drivetemp; sudo sensors`)
- packages: graphics: remove [gimp-gap](https://packages.debian.org/bullseye/gimp-gap) (removed from Debian)
- packages: network: remove [telegram-purple](https://packages.debian.org/bullseye/telegram-purple) (removed from Debian) and [purple-discord](https://packages.debian.org/bullseye/purple-discord) and [purple-rocketchat](https://packages.debian.org/bullseye/purple-rocketchat), [pidgin-opensteamworks](https://github.com/EionRobb/pidgin-opensteamworks)
- packages: audio/video: remove [subliminal](https://packages.debian.org/bullseye/subliminal)
- packages: games: remove [lutris](https://packages.debian.org/bullseye/lutris) (removed from Debian)
- packages: development: remove [checkinstall](https://packages.debian.org/bullseye/checkinstall), [fakeroot](https://packages.debian.org/bullseye/fakeroot), [reportbug](https://packages.debian.org/bullseye/reportbug), [meld](https://packages.debian.org/bullseye/meld)
- cleanup/packages: remove obsolete packages whose functionality is now included in core packages (`libreoffice-avmedia-backend-gstreamer`, `crda`, `gvfs-bin`)

### Fixed
- fix XFCE power manager unable to suspend the system on laptop lid close/low battery

---------------------

## [v3.1.1](https://gitlab.com/nodiscc/debian-live-config/releases/tag/3.1.1) - 2022-11-11

### Removed
- remove [nextcloud-desktop](https://packages.debian.org/bullseye/nextcloud-desktop) to decrease .ISO image size
- remove [zenity](https://packages.debian.org/bullseye/zenity) to decrease .ISO image size
- extras: remove [Signal Desktop](https://signal.org/download/) to decrease .ISO image size
- remove unfrequently used `firmware-netronome` to decrease image .ISO size

### Fixed
- decrease ISO image size to <2GB to allow upload on github releases

---------------------

## [v3.1.0](https://gitlab.com/nodiscc/debian-live-config/releases/tag/3.1.0) - 2022-11-08

### Added
- extras: add [Signal Desktop](https://signal.org/download/) encrypted messaging client
- extras: add [Thunderbird Conversations](https://addons.thunderbird.net/thunderbird/addon/gmail-conversation-view/) extension
- packages: development: add [mgitstatus](https://github.com/fboender/multi-git-status) (show status of multiple Git repositories)

### Changed
- update all packages to latest Debian Stable versions
- update documentation

---------------------

## [v3.0.1](https://gitlab.com/nodiscc/debian-live-config/releases/tag/3.0.1) - 2022-09-01

### Added
- packages: system/virtualization: add [libguestfs-tools](https://packages.debian.org/libguestfs-tools), [virt-p2v](https://packages.debian.org/virt-p2v), [libguestfs-rsync](https://packages.debian.org/libguestfs-rsync), [libguestfs-rescue](https://packages.debian.org/libguestfs-rescue)
- packages: internet: add [purple-discord](https://packages.debian.org/bullseye/purple-discord) (Discord messaging service plugin for pidgin/libpurple)

### Removed
- packages: remove [gnome-clocks](https://packages.debian.org/bullseye/gnome-clocks)
- packages: remove NVIDIA proprietary drivers from the default installation

### Changed
- update all packages to latest stable versions
- no longer install Linux kernel/firmware and NVIDIA drivers from backports, use versions from Debian Stable
- defaults/skel: autostart keepassxc on login
- defaults/skel: enable KeepassXC/Firefox integration by default
- defaults/skel: add keyboard shortcuts to tile the active window left/right/top right/bottom right (`Super+Left/Right/Up/Down`)
- defaults/skel: `.gitconfig`: remember git HTTP credentials, use rebase mode by default for `git pull`
- packages: install yt-dlp from [debian backports](https://packages.debian.org/bullseye-backports/yt-dlp) instead of [third-party](https://nodiscc.gitlab.io/toolbox/) repository
- firefox: always show the bookmarks toolbar (update [user.js](https://gitlab.com/nodiscc/user.js) to v0.4.0)

### Fixed
- fix boot in legacy BIOS mode (`Failed to load COM32 file vesamenu.c32`)
- fix unattended-upgrades configuration (automatically update packages from Debian Backports)
- fix XFCE power manager unable to suspend the system on laptop lid close/low battery

### Upgrade procedure

If you have a system installed from a previous version of `debian-live-config`:

- Recommended: [Backup](https://apps.gnome.org/app/org.gnome.DejaDup/) user data, [download](https://debian-live-config.readthedocs.io/en/latest/download-and-installation.html) the latest ISO image, reinstall (overwrite the existing installation), restore data from backups
- To upgrade without reinstalling:

```bash
# remove (or comment out) APT pinning configuration
sudo rm /etc/apt/preferences.d/99backports
# force downgrade of kernel/nvidia-driver to the stable version
sudo nano /etc/apt/preferences.d/99downgrade-backports
```

```bash
# paste this to /etc/apt/preferences.d/99downgrade-backports, save and exit
# always use kernel, firmware and nvidia drivers from stable
Package: linux-image-*
Pin: release a=bullseye
Pin-Priority: 1000

Package: linux-headers-*
Pin: release a=bullseye
Pin-Priority: 1000

Package: firmware-*
Pin: release a=bullseye
Pin-Priority: 1000

Package: nvidia-*
Pin: release a=bullseye
Pin-Priority: 1000
```

- Optionally, update your configuration according to [changes since the last release](https://gitlab.com/nodiscc/debian-live-config/-/compare/3.0.0...3.0.1). Changes to  `/etc/skel` will only take effect after creating a new user account.

---------------------

## [v3.0.0](https://gitlab.com/nodiscc/debian-live-config/releases/tag/3.0.0) - 2021-10-28

### Changed

- rebase on [Debian 11.1.0 "Bullseye"](https://www.debian.org/releases/bullseye/)
- doc: increase RAM requirements to 2GB/recommended 4GB
- apt: update APT sources lists/configuration
- replace [backintime](https://packages.debian.org/bullseye/backintime-qt) backup tool with [deja-dup](https://wiki.gnome.org/Apps/DejaDup)
- games: install lutris from official Debian repositories, remove third-party package download
- extras: use `.deb` packages to manage additional/unofficial software ([bleachbit-cleanerml](https://github.com/bleachbit/cleanerml), [yt-dlp](https://github.com/yt-dlp/yt-dlp), [pidgin-opensteamworks](https://github.com/eionrobb/pidgin-opensteamworks), [user.js](https://gitlab.com/nodiscc/user.js)), remove custom installation logic, update all extra packages to latest releases
- network/audio-video: replace [youtube-dl](https://packages.debian.org/bullseye/youtube-dl)/[streamlink](https://packages.debian.org/bullseye/streamlink) with [yt-dlp](https://github.com/yt-dlp/yt-dlp) ([third-party package](https://nodiscc.gitlab.io/toolbox/))
- skel: update and fix [conky](https://packages.debian.org/bullseye/conky-all) configuration for recent versions
- skel/session: don't autostart blueman bluetooth manager by default
- skel/session: don't autostart keepassxc by default
- skel: update default UI configuration for thunar, ristretto, xfce4-desktop, xfce4-panel
- skel: replace xfce4-power-manager notification icon with battery panel plugin
- skel: xfwm4: enable video compositing by default (transparency effects)
- skel: xfwm4: disable confusing "Use mouse wheel on title bar to roll up the window" setting
- skel: thunar: add custom right-click menu actions to restore files/directories with deja-dup, and analyze disk usage (baobab) in the selected directory
- skel: vlc: don't ask for network metadata access, disable it by default
- prevent PC speaker beep when logging out of desktop sessions
- reduce ISO image size (don't keep APT indices on the live filesystem)
- doc: update user/maintainer documentation/download links
- doc: installation: rotate GPG key (old key expired)
- doc: update alternative/suggested packages list, remove packages no longer available in Debian 11
- skel/desktop: update backgrounds/themes for Debian 11
- skel: update default bash aliases (alias `diff` to `colordiff`, don't alias `diff`)
- tools: update tests/build configuration and automation tools, make build completely non-interactive
- system/config: enable UFW firewall at boot by default
- enable plymouth boot screen by default in the installed system

### Added

- network: add support for more protocols in pidgin instant messenger: [Discord](https://packages.debian.org/bullseye/purple-discord), [Telegram](https://packages.debian.org/bullseye/telegram-purple), [Rocket.Chat](https://packages.debian.org/bullseye/purple-rocketchat), XMPP [HTTP upload](https://packages.debian.org/bullseye/purple-xmpp-http-upload) and [message carbons](https://packages.debian.org/bullseye/purple-xmpp-carbons), [OMEMO encryption](https://packages.debian.org/bullseye/purple-lurch)
- graphics: add [gcolor3](https://packages.debian.org/bullseye/gcolor3) color picker
- doc: add [Software: Extras](https://debian-live-config.readthedocs.io/en/latest/packages/extras.html) page listing all third-party downloads
- add live system language selection and custom theme in live media UEFI bootloader (GRUB)

### Removed

- system: remove [primus](https://packages.debian.org/bullseye/primus) (conflicts with nvidia drivers), [irqbalance](https://packages.debian.org/bullseye/irqbalance) (unused, 
- utilities: remove [xfce4-notes](https://packages.debian.org/buster/xfce4-notes) (package was removed from Debian 11)
- remove less used/unused packages by default, reduce dependencies and image size: [asunder](https://packages.debian.org/bullseye/asunder) (audio CD ripper), [xfburn](https://packages.debian.org/bullseye/xfburn) (CD/DVD burning), [libasound2-plugin-equal](https://packages.debian.org/bullseye/libasound2-plugin-equal) (can be replaced with [pulseaudio-equalizer](https://packages.debian.org/bullseye/pulseaudio-equalizer)),  [gimp-gmic](https://packages.debian.org/bullseye/gimp-gmic) (image processing utilities), [pulseaudio-module-zeroconf](https://packages.debian.org/bullseye/pulseaudio-module-zeroconf), [pandoc](https://packages.debian.org/bullseye/pandoc) (documentation generator), [advancecomp](https://packages.debian.org/bullseye/advancecomp) (compression utilities), [blender](https://packages.debian.org/bullseye/blender) (3D editor), [shellcheck](https://packages.debian.org/bullseye/shellcheck), [asciinema](https://packages.debian.org/bullseye/asciinema), [gnome-settings-daemon](https://packages.debian.org/bullseye/gnome-settings-daemon), [wine](https://packages.debian.org/bullseye/wine) (let lutris manage wine versions/architectures), [inkscape](https://packages.debian.org/bullseye/inkscape) vector editor, [pstoedit](https://packages.debian.org/bullseye/pstoedit), [gimp-help-fr](https://packages.debian.org/bullseye/gimp-help-fr), [cmatrix](https://packages.debian.org/bullseye/cmatrix), [gitg](https://packages.debian.org/bullseye/gitg) (git repository viewer), reduce number of default installed fonts
- extras: remove [xfce4-terminal-colorschemes](https://gitlab.com/nodiscc/xfce4-terminal-colorschemes)
- extras: remove custom [nano text editor syntax highlighting](https://github.com/scopatz/nanorc)
- remove custom grub configuration, revert to debian defaults
- remove [HTTPS everywhere](https://packages.debian.org/bullseye/webext-https-everywhere) firefox addon (replaced with built-in "HTTPS only" mode)

### Fixed

- apt: always install/upgrade Linux kernel and Nvidia drivers from [backports](https://backports.debian.org/)
- skel: fix default file associations for text and media files
- installer: fix unbootable system when selecting "whole disk with encrypted LVM" in debian installer disk partitioning options
- fix not working/partially working desktop session language selection

### Upgrade procedure

If you have a system installed from a previous version of `debian-live-config`:

- Recommended: [Backup](https://backintime.readthedocs.io/en/latest/) user data, [download](https://debian-live-config.readthedocs.io/en/latest/download-and-installation.html) the latest ISO image, reinstall (overwrite the existing installation), restore data from backups
- To upgrade without reinstalling:

```bash
# read Debian 11 release notes: https://www.debian.org/News/2021/20210814
# replace buster with bullseye in your APT sources
sudo sed -i 's/buster/bullseye/g' /etc/apt/sources.list /etc/apt/sources.list.d/*
# install the updated APT configuration
sudo rm -v /etc/apt/sources.list.d/debian-buster-updates-security-backports.list
wget https://gitlab.com/nodiscc/debian-live-config/-/blob/bullseye/config/archives/debian-updates-security-backports.list.chroot
sudo mv -v debian-updates-security-backports.list.chroot /etc/apt/sources.list.d/debian-updates-security-backports.list
# run the upgrade
sudo apt update && sudo apt dist-upgrade
# optionally, update your configuration according to changes since the last release:
# https://gitlab.com/nodiscc/debian-live-config/-/compare/2.2.5...3.0.0
# /etc/skel modifications will only take effect after creating a new user account
```

---------------------

## [v2.2.5](https://gitlab.com/nodiscc/debian-live-config/releases/tag/2.2.5) - 2020-12-16

### Removed

- remove [Liferea](https://packages.debian.org/buster/liferea) feed reader from default install
- remove [gnome-maps](https://packages.debian.org/buster/gnome-maps) from default install

### Fixed

- nano: fix loading of syntax highlighting configuratio from ~/.nano/*.nanorc


### Changed

- update third-party Lutris package to 0.5.8.1
- update documentation/.gitconfig examples
- tools: improve build/cleanup mechanisms

-------------------------------

## [v2.2.4](https://gitlab.com/nodiscc/debian-live-config/releases/tag/2.2.4) - 2020-10-22

### Added

- add [Lutris](https://lutris.net) gaming platform
- add sensible defaults for mousepad text editor

### Fixed

- fix display of virt-manager console (add missing  gir1.2-spiceclientgtk-3.0 package)


### Changed

- update all packages to latest version (Debian 10.6)
- replace ntp time synchronization service with [chrony](https://chrony.tuxfamily.org/)
- keyboard shortcuts: add ctrl+alt+shift+left/down/right/up to move current windows to the left/down/right/up workspace
- libvirt: set the default URI to qemu:///system (virsh now works without sudo or --connect)
- dotfiles/conky: don't draw shades by default
- update documentation
- tools: various Makefile improvements

-------------------------------

## [v2.2.3](https://gitlab.com/nodiscc/debian-live-config/releases/tag/2.2.3) - 2020-05-10

Bugfix release.

### Fixed

- packages: add non-free nvidia-driver (fix no display at X startup on nvidia cards)
- packages: fix inability to mount luks encrypted disks (missing libblockdev-crypto2 package)
- packages: fix lightdm not showing the user list (missing accountsservice package)
- doc: fix readthedocs TOC/typos/syntax, reorder graphics package list, update auto-generated documentation (make doc), add links to source mirrors

### Changed

- dotfiles: .bash_aliases: add example of return code indication in bash prompt
- tools: remove unused build dependencies (xmlstarlet, shellcheck), add gnupg to build dependencies (checksums signing), add python3-venv to build dependencies (doc generation)

-------------------------------

## [v2.2.2](https://gitlab.com/nodiscc/debian-live-config/-/tags/2.2.2) - 2020-04-11

### Changed

- Disable window manager compositor by default (improve video performance/prevent tearing)
- Update [user.js](https://gitlab.com/nodiscc/user.js) to 0.1
- Remove unused locales from live system (only keep en/fr), decrease iso image size

### Added

- Documentation at https://debian-live-config.readthedocs.io/ (auto-generated with Sphinx/python script)

### Fixed

- Fix APT sources lists not present in the final image
- Improve/cleanup makefile and package lists
- Fix error during installation in EFI boot mode


-------------------------------


## [v2.2.1](https://gitlab.com/nodiscc/debian-live-config/-/tags/2.2.1) - 2020-03-14

### Changed

- remove all plymouth/wallpaper customizations, use Debian defaults
- display plymouth boot loading screen
- Makefile: move 3rd party downloads to separate file, improve 'clean' target, improve idempotence/separation of concerns
- skel: quodlibet: set default rating to 0
- skel: xfwm: decrease default number of workspaces to 2
- skel: xfwm4: disable window shadows
- update README

### Added

- add third party package for https://github.com/EionRobb/pidgin-opensteamworks/
- add third party download for https://addons.mozilla.org/en-US/firefox/addon/keepassxc-browser/
- add third party download for https://addons.mozilla.org/en-US/firefox/addon/cookie-autodelete/
- add third party download for https://gitlab.com/nodiscc/user.js
- add third-party download for https://github.com/az0/cleanerml
- add (disabled) third party download for  https://www.sublimetext.com/
- Makefile: add a target to generate a TODO.md from a list of gitea issues, add TODO.md

### Removed

- remove Samba server

### Fixed

- fix broken installation of graphics/image packages list
- associate SVG files with ristretto

-------------------------------

## [v2.2](https://gitlab.com/nodiscc/debian-live-config/releases/tag/2.2) - 2020-03-08

Initial release, git repository reset and rebuilt from scratch. See commit messages and documentation.

<!--
### Changed
### Added
### Removed
### Fixed
### Security
### Deprecated
-->
