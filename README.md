![logo](assets/png/Celestial-side.png)

**This is the official base source code of Celestial Linux by Aclevo**. Fork of https://gitlab.com/nodiscc/debian-live-config

Celestial Linux is a live and installable operating system built with [live-build](https://packages.debian.org/trixie/live-build), based on Debian 13.8 "trixie" (amd64) and shipping the KDE Plasma 6 desktop.

Celestial 5.3.1 is a bug-fix and feature release on top of 5.3.0. It switches the installed desktop to Plasma Wayland, builds the installed initramfs with dracut, fixes hibernation and Fast Startup resume, and fixes bugs found by stress tests across Hub, recovery, snapshots, updates, boot guard and the desktop.

**Download:** [celestial-5.3.1-rootless-amd64.iso](https://archive.org/download/celestial-5.3.1-amd64/celestial-5.3.1-rootless-amd64.iso) — 2.0 GiB

The documentation on configuring this project can be found here: https://debian-live-config.readthedocs.io/en/latest/custom.html

# Stay in touch with us! **[Join Our Discord](https://discord.gg/C6QVUKnJRq)** or **[Join our Matrix](https://matrix.to/#/#aclevo-general:matrix.org)**


## What's in the image

- Base: Debian 13.8 "trixie" (amd64), with `trixie-updates`, `trixie-security` and `trixie-backports`
- Desktop: KDE Plasma 6.3.6 (Wayland session by default, Plasma X11 session available)
- Display manager: SDDM on Wayland with KWin (Celestial theme derived from Breeze, with **Restart options** on the login screen). The installed desktop defaults to Plasma Wayland with XWayland off; Plasma X11 stays selectable at login. See `doc/wayland/README.md`
- KDE applications: Dolphin, Konsole, Kate, Ark, Spectacle, Gwenview
- Live system (runs entirely in memory, unlock password `live`) and the Calamares installer (offline; Btrfs with zstd:3 and snapper snapshots)
- Installed-system initramfs: built with dracut (generic image, zstd compression, Btrfs subvolume root, resume and Plymouth) into `/boot/initrd.img-*`; the live ISO keeps initramfs-tools with zstd for its live-boot initrd
- Swap: `zram-tools` gives the session a compressed swap device sized to RAM (zstd, priority 100, `/etc/default/zramswap`) with `vm.swappiness = 100`, so a full session compresses pages instead of stalling
- Fast Startup: "Shut Down (Fast Startup)" logs the session out and hibernates the kernel, and the next power-on resumes it straight to the login screen. It provisions its own resume-capable swap area on the installed system; the live session refuses it, because its zram swap cannot hold a hibernation image. See `doc/md/fast-startup.md`
- Crash screen: on a kernel panic a kexec crash kernel shows a full-screen Celestial crash screen on the firmware framebuffer, saves the panic log to `/var/log/celestial-crash/` and reboots after 30 s. It reserves 128 MB on machines with at least 512 MB RAM (none below) with `crashkernel=`. Press O for **Restart options** (Full restart or Power off; the 30 s countdown still defaults to a normal reboot). See `doc/crash-screen.md`
- Restart options: a "Restart options" menu restarts just Plasma, SDDM, user space (`systemctl soft-reboot`), the kernel (`kexec`) or the whole computer. The SDDM login screen has a **Restart options** button (Celestial theme, PAM authentication before login), and the userspace crash screen has a keyboard **Restart options** page. Root actions go through one helper; the desktop and login screen authenticate first. See `doc/md/restart-options.md` and `doc/login-restart/README.md`
- Celestial Hub: a GTK3 app in the application menu (System > Celestial Hub) and on the desktop that brings updates, snapshots and recovery together. It lists pending updates and installs them after a clear confirmation (the automatic pre-update snapshot runs first), lists snapshots with usability and the last-good mark, creates snapshots, rolls back to a chosen snapshot, shows the system health report, explains or schedules Celestial Recovery, and runs Update from ISO with a plan and snapshot. See `doc/celestial-hub/README.md`


## Building from source

One command builds the ISO, runs the ten gates and writes the release files. The build needs root for `live-build`, a privileged container runtime, and about 15 GB of disk; it takes 30 to 90 minutes.

```bash
sudo apt install -y docker.io              # or podman, run as root
make iso                                   # pinned debian:13.8 container, any host distribution
sudo ./scripts/build-iso.sh --no-container  # on Debian 13 "trixie", without a container
```

The container needs `--privileged` device nodes: `debootstrap` writes `/dev/null` inside the build chroot, and an unprivileged user namespace leaves it a regular file, which fails package postinstalls late in the chroot stage. A rootful Docker daemon works; rootless podman is refused with a message.

`scripts/build-iso.sh` installs the build dependencies, runs `make download_extra`, `make build` (`lb clean --all`, `lb config`, `lb build`) and `make checksums`, then writes `iso/BUILD-INFO` (commit, `SOURCE_DATE_EPOCH`, sizes, sha256/sha512, tool versions) and `iso/gates.log`. It always runs from the repository root, so a build tree holding older copies of the gate scripts cannot supply them, and it exits non-zero as soon as a gate fails.

Before publishing, assert that the sealed rootfs still carries the setuid/setgid modes the administrative tools need (`sudo`, `pkexec`, `fusermount3`, ...). This runs automatically at the end of `lb build` / `make build`:

```bash
make check_modes
```

The same build step also records the package list from the chroot that is about to be sealed and asserts it against the finished image, so `binary/live/filesystem.packages` describes what the ISO actually contains.

The mode inventory lives in `config/special-modes.list` (`path mode owner group` per line, data only): `config/hooks/normal/0915-fix-special-modes.hook.chroot` re-applies the same file inside the build chroot and the check asserts it on the sealed image, so the two cannot drift. It covers the setuid/setgid tools plus the paths Debian creates from a postinst - `/etc/shadow`, `/var/cache/man`, the cron spools - whose ownership a chroot seeded from an unpacked rootfs keeps flattened.

To compare ownership against the packages themselves, `scripts/audit-ownership.sh <filesystem.squashfs> <deb-cache>` reads the `data.tar` member of every package archive plus the image's `dpkg-statoverride`, and reports each path whose owner does not match what dpkg would install.

## Testing the live image

`scripts/smoke-harness.sh` boots a built ISO headless in QEMU, logs in on the serial console as the live user and runs two guest scripts against the running session:

- `scripts/verify-admin.sh` - the setuid/setgid modes are still on `sudo`, `pkexec`, `fusermount3`, `crontab`, ..., `sudo -n` runs without a password, and the Flatpak document portal is mounted on `/run/user/1000/doc` (it also records `pkexec`, which currently asks for a password)
- `scripts/smoke-session.sh` - opens Firefox, Thunderbird, GNOME Software, VLC, mpv and three terminals, then samples memory, window count and `plasmashell` every 5 s for two minutes

```bash
sudo apt install -y qemu-system-x86 curl libarchive-tools   # bsdtar
./scripts/smoke-harness.sh -m 2048 iso/celestial-5.3.1-debian-trixie-amd64.iso
```

The guest scripts are served by `scripts/smoke-serve.py` and POST their reports back to it, so a session that hangs still leaves its last samples on the host. The harness prints a PASS/FAIL line per expectation and exits non-zero when one fails; it works only in a temporary directory, and `-k` keeps the reports, screenshots, QEMU log and console transcript, `-o DIR` copies the reports out.

Hibernation is not part of that run: it needs an installed system with a disk swap. `scripts/smoke-fast-startup.sh` is a separate, slow, opt-in check that installs the ISO into a virtual disk with an unattended preseed, boots it, runs `celestial-fast-startup fast-shutdown`, then boots the same disk again and asserts that `dmesg` shows the kernel resuming (`PM: hibernation: hibernation entry` from the attempt plus `hibernation exit` after the restore, which is what survives in the restored dmesg buffer), that the boot loader's entry carries the `resume=` the helper wrote, and that the login screen came back:

```bash
./scripts/smoke-fast-startup.sh iso/celestial-5.3.1-debian-trixie-amd64.iso
./scripts/smoke-fast-startup.sh --self-test     # the harness itself, no ISO or QEMU
```

With `--stock-iso` it installs a plain Debian netinst image instead (mirror on, the helper and its config fetched from the harness, SDDM installed from the mirror in the installed system because the netinst's `cdrom:` apt source is dropped there), which is enough to exercise the same hibernate/resume path when no Celestial image is at hand. With `--celestial-iso` it drives the released Celestial image through that image's own `live-installer` and then installs this tree's helper, config, SDDM wiring and launcher entries into the target, because the released image predates the feature: the result is a hybrid (released image plus the code under test), not a sealed Celestial build, and it installs without a swap partition so the helper's own swap file and `resume_offset=` are exercised. `--cycles N` (default 2) repeats the hibernate-and-resume pair on the same disk, so one run shows the cycle is repeatable; it prints PASS/FAIL per expectation per cycle and returns non-zero on any failure. `-k` keeps the preseed, serial logs, guest reports and the disk image, and `-d DISK` reuses an already-installed disk to skip the install phase. The last end-to-end run (two cycles on a fresh install, no failures) and its transcripts are in `doc/fast-startup-verification/`. The guest reports are uploaded with `curl`, so each step first brings the guest network up (`dhcpcd`) if the installer left it without an IPv4 lease.

The ISO image is written to `live-image-amd64.hybrid.iso` in the repository root. To rename it to the Celestial naming scheme, generate checksums and check its size:

```bash
make checksums       # -> iso/celestial-5.3.1-debian-trixie-amd64.iso + SHA512SUMS
make test_imagesize  # fails if the image is larger than 2GB
```

## Reproducible builds and release verification

live-build stamps one timestamp (`SOURCE_DATE_EPOCH`) into the ISO volume date, the squashfs and every file it generates. By default it takes the time the build started, so two builds of the same source produced different checksums. `auto/config` and `auto/build` pin it through `scripts/source-date-epoch.sh`:

1. `$SOURCE_DATE_EPOCH`, when the caller sets one,
2. the commit date of `HEAD`, so one commit always builds to the same image,
3. `config/source-date-epoch` (the release date) for an unpacked source archive with no git history.

Building the same commit therefore reproduces its ISO byte for byte. To build as if the tree were a different revision, set the timestamp yourself:

```bash
SOURCE_DATE_EPOCH=1796083200 make build
```

Releases are published with their checksums and, when the maintainer signs them, the detached signature and public key:

```bash
sha512sum -c SHA512SUMS                  # verify the downloaded ISO
 gpg --verify SHA512SUMS.sign SHA512SUMS  # with celestial-release.key in the keyring
```

When building directly on Debian 13, `make install_buildenv` installs the build dependencies, and `make all` runs `install_buildenv`, `download_extra` and `build` (requires root privileges for `lb`).

Allow about 15GB of disk space for the build tree; a build takes 30 to 90 minutes depending on the network and CPU.

`make download_extra` fetches optional third-party packages and browser extensions (see `Makefile.extra`); components that are no longer available upstream are reported and skipped.


## Release assets

GitHub rejects a release asset of 2 GiB or more, so the 2.0 GiB image is not stored on the code host at all. It is published as a single file from the Internet Archive, and the GitHub release carries only the checksum that names it:

```bash
make release_assets   # -> iso/SHA512SUMS, one line for the whole image
```

Download the image directly, with no reassembly step:

```bash
wget https://archive.org/download/celestial-5.3.1-amd64/celestial-5.3.1-rootless-amd64.iso
sha512sum -c SHA512SUMS
```

`SHA512SUMS` lists that one file, so the download is verified in a single step. `scripts/release-assets.sh` also deletes the `*.iso.part-*` files and `REASSEMBLE.txt` that releases before 5.0.0 shipped.

`.github/workflows/build-iso.yml` builds with `scripts/build-iso-rootless.sh --release` on every push to `main`, version tag push and pull request that touches the build, runs the same gates as `make check`, and uploads `BUILD-INFO`, `SHA512SUMS` and `gates.log` as workflow artifacts (never the ISO). A newly pushed `v*` tag or a manual run with a new `release_tag` creates a new draft release with `SHA512SUMS` attached; it refuses to modify an existing tag, release or asset. The image is uploaded to the Internet Archive item separately, under the file name the release notes link to.

Mirror networks and CDN-backed object storage are still the usual long-term home for an image this size; the Internet Archive is what serves it today.

## Release process

```bash
make checksums                                     # rename + checksum the ISO
make release_assets                                # release asset: iso/SHA512SUMS for the single image
#   upload iso/<name>.iso to the Internet Archive item, then tag it v<version>
make sign_checksums MAINTAINER_EMAIL=you@example.org   # sign SHA512SUMS with your GPG key
make release_archive                               # source archive
```

See `doc/md/custom.md` for the full maintainer checklist and customisation options.
