#!/bin/bash
# Fail the build when the sealed rootfs ships build-time residue.
#
# The squashfs is made from the build chroot, which the binary stage has just run
# apt in (squashfs-tools is installed to build the image and removed afterwards),
# so build scratch and downloaded APT indexes end up in the chroot at exactly the
# moment the image is created. The 5.0.0 image shipped /tmp/lbrun/,
# /tmp/orphans.txt, 361 MiB of /var/lib/apt/lists and root's .cache/.aptitude/
# .wget-hsts. config/rootfs/excludes keeps them out of the squashfs; this check
# proves the published image carries none of it, because that exclude list is the
# only thing between the chroot and the ISO.
#
# usage: scripts/check-image-hygiene.sh [path/to/filesystem.squashfs]
set -eu

die() {
	echo "check-image-hygiene: $*" >&2
	exit 1
}

SQUASHFS=${1:-binary/live/filesystem.squashfs}

[ -f "$SQUASHFS" ] || die "no squashfs at '$SQUASHFS' (did the binary stage run?)"
command -v unsquashfs >/dev/null 2>&1 || die "'unsquashfs' is required (squashfs-tools)"

listing=$(unsquashfs -l "$SQUASHFS" 2>/dev/null | sed 's|^squashfs-root||')
[ -n "$listing" ] || die "cannot list $SQUASHFS"

# Build tooling that must never reach the image. gcc/g++/make/dpkg-dev are the
# real toolchain; live-build, debootstrap and the ISO tools are the build system;
# apt-utils is installed by the binary stage itself. cpp and gdb are deliberately
# absent from this list: they are hard dependencies of the Plasma stack
# (documented in config/package-lists/desktop-kde.list.chroot).
#
# squashfs-tools, grub-pc-bin and grub-efi-amd64-bin are NOT build residue any
# more: Calamares unpacks the live SquashFS with unsquashfs, and its bootloader
# job runs grub-install against the target, which needs the GRUB modules and
# installers in the live image. They come from calamares.list.chroot.
build_packages='live-build|debootstrap|xorriso|mtools|apt-utils|build-essential|gcc|g\+\+|make|dpkg-dev|libc6-dev|debhelper|devscripts|fakeroot|cmake|meson|ninja-build|autoconf|automake|libtool|syslinux|syslinux-common|isolinux'

installed=$(unsquashfs -cat "$SQUASHFS" var/lib/dpkg/status 2>/dev/null) ||
	die "cannot read /var/lib/dpkg/status from $SQUASHFS"
packages=$(printf '%s\n' "$installed" | awk '
	BEGIN { RS = "" }
	{
		package = ""; status = ""
		n = split($0, line, "\n")
		for (i = 1; i <= n; i++) {
			if (line[i] ~ /^Package: /) package = substr(line[i], 10)
			else if (line[i] ~ /^Status: /) status = substr(line[i], 9)
		}
		if (status == "install ok installed") print package
	}')
[ -n "$packages" ] || die "cannot render the installed package list from $SQUASHFS"
package_count=$(printf '%s\n' "$packages" | wc -l)

bad_packages=$(printf '%s\n' "$packages" | grep -xE "$build_packages" || true)

# /tmp itself must stay (mode 1777, mounted over at boot), its contents must not.
bad_tmp=$(printf '%s\n' "$listing" | awk '/^\/tmp\/./' || true)

# Only the directory itself may remain; apt recreates partial/ on the first
# `apt update`.
bad_lists=$(printf '%s\n' "$listing" |
	awk '$0 ~ /^\/var\/lib\/apt\/lists\// && $0 != "/var/lib/apt/lists/partial"' || true)

bad_cache=$(printf '%s\n' "$listing" |
	awk '/^\/var\/cache\/apt\/archives\/.*\.deb$/ || /^\/var\/cache\/apt\/(src)?pkgcache\.bin$/' || true)

# The installer stage downloads its packages into /binary.deb in the chroot; the
# 5.0.0 image shipped 540 MiB of them.
bad_binary_deb=$(printf '%s\n' "$listing" | awk '/^\/binary\.deb(\/|$)/' || true)

bad_root=$(printf '%s\n' "$listing" | awk '/^\/root\/(\.cache|\.aptitude|\.wget-hsts)(\/|$)/' || true)

fail=0
report() {
	[ -n "$2" ] || return 0
	fail=1
	printf 'check-image-hygiene: %s:\n' "$1" >&2
	printf '%s\n' "$2" | sed 's/^/  /' | head -20 >&2
	extra=$(printf '%s\n' "$2" | wc -l)
	[ "$extra" -le 20 ] || echo "  ... and $((extra - 20)) more" >&2
}

report "build tooling installed" "$bad_packages"
report "/tmp is not empty" "$bad_tmp"
report "APT package indexes shipped" "$bad_lists"
report "APT caches shipped" "$bad_cache"
report "installer package cache (/binary.deb) shipped" "$bad_binary_deb"
report "root's build state shipped" "$bad_root"

[ "$fail" -eq 0 ] ||
	die "the sealed rootfs carries build residue (see config/rootfs/excludes)"

echo "check-image-hygiene: OK ($package_count packages, no build tooling, /tmp empty, no APT indexes, caches or root residue)"
