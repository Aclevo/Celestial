#!/bin/bash
# Rebuild the Celestial crash screen binary and its data files.
#
# The crash screen runs as PID 1 of the kexec crash initrd. It is a small C
# program linked against the image's libc and libqrencode (both copied into the
# crash initrd by /usr/local/sbin/celestial-crash-setup). It is compiled in a
# pinned debian:13.8 container so the binary matches the trixie libraries of
# the image, without root on the host.
#
# usage: scripts/build-crash-screen.sh [--fonts]
#   --fonts   also regenerate crash-font.h from the host DejaVu fonts
#
# Writes:
#   config/includes.chroot/usr/lib/celestial/crash/crash-screen
#   config/includes.chroot/usr/lib/celestial/crash/logo.ppm  (with --fonts)
# and leaves the generated source in config/crash-screen/.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
SRC=$REPO_ROOT/config/crash-screen
DEST=$REPO_ROOT/config/includes.chroot/usr/lib/celestial/crash
CONTAINER_IMAGE=${CELESTIAL_BUILD_IMAGE:-debian:13.8}
FONTS=0

for arg in "$@"; do
	case $arg in
	--fonts) FONTS=1 ;;
	*)
		echo "build-crash-screen: unknown argument: $arg" >&2
		exit 1
		;;
	esac
done

mkdir -p "$DEST"
if [ "$FONTS" -eq 1 ]; then
	python3 "$SRC/gen-font.py" "$SRC/crash-font.h"
	# The logo is composited on the exact background colour the screen uses
	# (#0a2a66). The source logo is dark blue for light backgrounds, so its
	# blue parts are recoloured to a light ice blue; the yellow stars stay.
	python3 - "$REPO_ROOT/assets/png/Celestial-side.png" "$DEST/logo.ppm" <<'PY'
import sys
from PIL import Image
src, dst = sys.argv[1], sys.argv[2]
im = Image.open(src).convert('RGBA')
px = im.load()
w, h = im.size
for y in range(h):
    for x in range(w):
        r, g, b, a = px[x, y]
        if a == 0:
            continue
        if b > r + 25 and b > g + 25:
            lum = min(1.0, (r + g + b) / (3.0 * 137.0))
            l = 0.72 + 0.28 * lum
            px[x, y] = (int(255 * l), int(255 * l), 255, a)
bg = Image.new('RGBA', im.size, (10, 42, 102, 255))
bg.alpha_composite(im)
nw = 420
nh = round(h * nw / w)
bg.resize((nw, nh), Image.LANCZOS).convert('RGB').save(dst)
PY
	chmod 0644 "$DEST/logo.ppm"
fi

[ -f "$SRC/crash-font.h" ] || {
	echo "build-crash-screen: no $SRC/crash-font.h: run with --fonts first" >&2
	exit 1
}

command -v podman >/dev/null 2>&1 || {
	echo "build-crash-screen: podman is required" >&2
	exit 1
}

podman run --rm -v "$SRC":/src -v "$DEST":/out "$CONTAINER_IMAGE" bash -c '
	set -eu
	export DEBIAN_FRONTEND=noninteractive
	apt-get update -qq >/dev/null 2>&1
	apt-get install -y -qq --no-install-recommends gcc libc6-dev libqrencode-dev >/dev/null 2>&1
	gcc -O2 -Wall -Wextra -Werror -o /tmp/crash-screen /src/crash-screen.c -I/src -lqrencode
	install -m 0755 /tmp/crash-screen /out/crash-screen
'
echo "I: built $DEST/crash-screen ($(stat -c %s "$DEST/crash-screen") bytes)"
