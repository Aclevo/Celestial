#!/usr/bin/env bash
# Build the Celestial ISO with one command.
#
# By default the build runs inside the pinned Debian container, so the host only
# needs podman or docker. On a Debian 13 "trixie" host, --no-container builds
# directly (as root, which live-build requires).
#
# The code path is the maintainer's: make download_extra, make build (lb clean
# --all, lb config, lb build) and make checksums. auto/build runs the five gates
# at the end of lb build, and their exit status is this script's exit status, so
# an image that lost its setuid/setgid modes, its package manifest, its hygiene,
# a desktop entry or its Fast Startup wiring cannot be produced and reported as
# successful.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO_ROOT"

CONTAINER_IMAGE=${CELESTIAL_BUILD_IMAGE:-debian:13.8}
RUNTIME=${CELESTIAL_BUILD_RUNTIME:-auto}
USE_CONTAINER=1

usage() {
	cat <<'EOF'
Usage: scripts/build-iso.sh [--no-container] [--image IMAGE] [--help]

Build the Celestial ISO, run the four build gates and write the release files.

Options:
  --no-container    build on this host instead of in a container (Debian 13 only)
  --image IMAGE     container image to build in (default: debian:13.8)
  --runtime RUNTIME container runtime: auto (default), docker or podman
  --help            show this help

Environment:
  CELESTIAL_BUILD_IMAGE     same as --image
  CELESTIAL_BUILD_RUNTIME   same as --runtime

The container must be able to create device nodes: debootstrap writes /dev/null
inside the build chroot, and an unprivileged user namespace silently leaves it a
regular file, which makes package postinstalls fail much later in the chroot
stage. Docker (rootful) works; rootless podman does not, so --runtime podman is
refused when podman reports itself rootless.

Output:
  iso/celestial-<version>-debian-trixie-amd64.iso
  iso/SHA512SUMS          checksum of the whole image
  iso/BUILD-INFO          commit, SOURCE_DATE_EPOCH, sizes, hashes, tool versions
  iso/gates.log           the four gate result lines from the build

A failing gate fails the build; nothing is published by this script.
EOF
}

while [ $# -gt 0 ]; do
	case $1 in
	--no-container) USE_CONTAINER=0 ;;
	--image)
		CONTAINER_IMAGE=${2:?--image needs a value}
		shift
		;;
	--runtime)
		RUNTIME=${2:?--runtime needs a value}
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		echo "build-iso: unknown argument: $1" >&2
		usage >&2
		exit 2
		;;
	esac
	shift
done

die() {
	echo "build-iso: $*" >&2
	exit 1
}

install_deps() {
	export DEBIAN_FRONTEND=noninteractive
	apt-get update
	# live-build only Depends on cpio and debootstrap; every other host tool
	# (apt-utils, squashfs-tools, xorriso, the bootloader packages) is checked at
	# runtime and aborts the build mid-way when absent, so list the whole
	# toolchain instead of relying on recommends.
	apt-get install -y \
		live-build make build-essential wget git ca-certificates debootstrap \
		rsync gnupg colordiff unzip file bzip2 xz-utils cryptsetup systemd-container \
		apt-utils squashfs-tools xorriso mtools dosfstools \
		isolinux syslinux-common syslinux-efi grub-pc-bin grub-efi-amd64-bin memtest86+
	for cmd in lb unsquashfs mksquashfs xorriso mcopy mkfs.vfat; do
		command -v "$cmd" >/dev/null 2>&1 ||
			die "build host tool '$cmd' is missing after installing the build dependencies"
	done
}

check_host() {
	[ "$(id -u)" -eq 0 ] ||
		die "--no-container needs root (live-build mounts and chroots); drop it to build in a container"
	local codename=""
	[ -r /etc/os-release ] && codename=$(. /etc/os-release && echo "${VERSION_CODENAME:-}")
	[ "$codename" = trixie ] ||
		die "--no-container needs Debian 13 \"trixie\" (this host reports '${codename:-unknown}'); drop it to build in the pinned container"
}

write_metadata() {
	local iso sha256 sha512
	iso=$(ls -t iso/*.iso 2>/dev/null | head -n1 || true)
	[ -n "$iso" ] || die "no ISO found under iso/ after the build"
	[ -s build.log ] || die "build.log is missing, so auto/build did not run the build"
	sha256=$(sha256sum "$iso" | cut -d' ' -f1)
	sha512=$(sha512sum "$iso" | cut -d' ' -f1)
	{
		echo "iso: $(basename "$iso")"
		echo "iso_bytes: $(stat -c %s "$iso")"
		echo "sha256: $sha256"
		echo "sha512: $sha512"
		echo "commit: $(git rev-parse HEAD 2>/dev/null || echo unknown)"
		echo "commit_subject: $(git log -1 --pretty=%s 2>/dev/null || echo unknown)"
		echo "source_date_epoch: $(./scripts/source-date-epoch.sh 2>/dev/null || echo unknown)"
		echo "built_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
		echo "live_build: $(lb --version 2>/dev/null | head -n1)"
		echo "squashfs_tools: $(mksquashfs -version 2>/dev/null | head -n1)"
		echo "xorriso: $(xorriso -version 2>/dev/null | head -n1)"
	} >iso/BUILD-INFO

	# auto/build tees the whole build to build.log; keep the four result lines as
	# a small artifact. If they are absent the gates did not run, which is a
	# failure rather than a pass.
	grep -E '^(check-special-modes|check-package-manifest|check-image-hygiene|check-desktop-entries):' \
		build.log >iso/gates.log ||
		die "the gate result lines are missing from build.log, so the gates did not run"

	cat iso/BUILD-INFO
	echo
	cat iso/gates.log
	echo
	echo "build-iso: OK ($(basename "$iso"), sha256 $sha256)"
}

build_iso() {
	install_deps
	make download_extra
	make build
	make checksums
	write_metadata
}

container_runtime() {
	case "$RUNTIME" in
	docker | podman)
		command -v "$RUNTIME" >/dev/null 2>&1 || return 1
		echo "$RUNTIME"
		;;
	auto)
		# Docker is the default because a rootful daemon can create the device
		# nodes debootstrap needs; podman is only usable when it runs as root.
		if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
			echo docker
		elif command -v podman >/dev/null 2>&1 && podman info >/dev/null 2>&1; then
			echo podman
		else
			return 1
		fi
		;;
	*)
		echo "build-iso: unknown runtime '$RUNTIME' (expected auto, docker or podman)" >&2
		return 1
		;;
	esac
}

if [ "$USE_CONTAINER" -eq 1 ]; then
	runtime=$(container_runtime) ||
		die "no usable container runtime (tried '$RUNTIME'): install docker, or run as root on Debian 13 with --no-container"
	if [ "$runtime" = podman ] &&
		[ "$(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null)" = true ]; then
		die "rootless podman cannot create the build chroot's device nodes, and debootstrap leaves /dev/null a regular file so package postinstalls fail late in the chroot stage; use docker or run on Debian 13 with --no-container"
	fi
	# Rootless podman maps container root to the invoking user; a rootful docker
	# daemon does not, so hand the tree back to the host user afterwards.
	"$runtime" run --privileged --rm -i \
		-e CELESTIAL_HOST_UID="$(id -u)" \
		-e CELESTIAL_HOST_GID="$(id -g)" \
		-v "$REPO_ROOT:/build" -w /build \
		"$CONTAINER_IMAGE" \
		bash /build/scripts/build-iso.sh --no-container
else
	check_host
	build_iso
	if [ "${CELESTIAL_HOST_UID:-0}" -ne 0 ] || [ "${CELESTIAL_HOST_GID:-0}" -ne 0 ]; then
		chown -R "${CELESTIAL_HOST_UID}:${CELESTIAL_HOST_GID}" "$REPO_ROOT"
	fi
fi
