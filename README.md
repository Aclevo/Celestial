![logo](assets/png/Celestial-side.png)

**This is the official base source code of Celestial Linux by Aclevo**. Fork of https://gitlab.com/nodiscc/debian-live-config

Celestial Linux is a live and installable operating system built with [live-build](https://packages.debian.org/trixie/live-build), based on Debian 13.8 "trixie" (amd64) and shipping the KDE Plasma 6 desktop.

The documentation on configuring this project can be found here: https://debian-live-config.readthedocs.io/en/latest/custom.html

# Stay in touch with us! **[Join Our Discord](https://discord.gg/C6QVUKnJRq)** or **[Join our Matrix](https://matrix.to/#/#aclevo-general:matrix.org)**


## What's in the image

- Base: Debian 13.8 "trixie" (amd64), with `trixie-updates`, `trixie-security` and `trixie-backports`
- Desktop: KDE Plasma 6.3.6 (Wayland session by default, Plasma X11 session available)
- Display manager: SDDM (Breeze theme)
- KDE applications: Dolphin, Konsole, Kate, Ark, Spectacle, Gwenview
- Live system (runs entirely in memory, unlock password `live`) and graphical/text installer
- Swap: `zram-tools` gives the session a compressed swap device sized to RAM (zstd, priority 100, `/etc/default/zramswap`) with `vm.swappiness = 100`, so a full session compresses pages instead of stalling


## Building from source

The image must be built on Debian 13 "trixie". On another distribution, build inside a pinned Debian 13.8 container:

```bash
# from the repository root
sudo apt install -y podman
podman run --privileged --rm -it -v "$PWD":/build -w /build debian:13.8 bash

# inside the container
apt update
apt install -y live-build make wget git ca-certificates debootstrap rename colordiff
```

Then run the build stages (inside the container, from the repository root):

```bash
lb config
lb bootstrap
lb chroot
lb installer
lb binary
```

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
./scripts/smoke-harness.sh -m 2048 iso/celestial-5.0.0-debian-trixie-amd64.iso
```

The guest scripts are served by `scripts/smoke-serve.py` and POST their reports back to it, so a session that hangs still leaves its last samples on the host. The harness prints a PASS/FAIL line per expectation and exits non-zero when one fails; it works only in a temporary directory, and `-k` keeps the reports, screenshots, QEMU log and console transcript, `-o DIR` copies the reports out.

The ISO image is written to `live-image-amd64.hybrid.iso` in the repository root. To rename it to the Celestial naming scheme, generate checksums and check its size:

```bash
make checksums       # -> iso/celestial-5.0.0-debian-trixie-amd64.iso + SHA512SUMS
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


## Release process

```bash
make checksums                                     # rename + checksum the ISO
make sign_checksums MAINTAINER_EMAIL=you@example.org   # sign SHA512SUMS with your GPG key
make release_archive                               # source archive
```

See `doc/md/custom.md` for the full maintainer checklist and customisation options.
