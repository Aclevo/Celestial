#!/bin/bash
# Rebuild the PAM helper for the SDDM login screen's Restart options menu.
# It is compiled in a pinned debian:13.8 container so the binary matches the
# trixie libc and libpam of the image, without root on the host.
#
# usage: scripts/build-sddm-auth.sh
# Writes: config/includes.chroot/usr/libexec/celestial-sddm-auth
# The mode and owner are in config/special-modes.list and are applied by the
# build hooks and the rootless pack step.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
SRC=$REPO_ROOT/config/sddm-greeter
DEST=$REPO_ROOT/config/includes.chroot/usr/libexec
CONTAINER_IMAGE=${CELESTIAL_BUILD_IMAGE:-debian:13.8}

[ -f "$SRC/celestial-sddm-auth.c" ] || {
	echo "build-sddm-auth: no $SRC/celestial-sddm-auth.c" >&2
	exit 1
}
command -v podman >/dev/null 2>&1 || {
	echo "build-sddm-auth: podman is required" >&2
	exit 1
}
mkdir -p "$DEST"
podman run --rm -v "$SRC":/src:ro -v "$DEST":/out "$CONTAINER_IMAGE" bash -c '
	set -eu
	export DEBIAN_FRONTEND=noninteractive
	apt-get update -qq >/dev/null 2>&1
	apt-get install -y -qq --no-install-recommends gcc libc6-dev libpam0g-dev >/dev/null 2>&1
	gcc -O2 -Wall -Wextra -Werror -o /tmp/celestial-sddm-auth /src/celestial-sddm-auth.c -lpam
	install -m 0755 /tmp/celestial-sddm-auth /out/celestial-sddm-auth
'
echo "I: built $DEST/celestial-sddm-auth ($(stat -c %s "$DEST/celestial-sddm-auth") bytes)"
