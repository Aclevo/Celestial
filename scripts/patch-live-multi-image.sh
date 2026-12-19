#!/bin/bash
# Make live-boot stack every read-only image, not only the first.
#
# live-boot mounts every live/*.squashfs of the medium, but 9990-overlay.sh then
# unions only ${rootfs}, the first word of rootfslist:
#
#     rootfs=${rootfslist%% }
#     ...
#     rootfs_dir="${rootfs}${dir}"
#     do_union ${unionmountpoint} ${cow_dir} ${rootfs_dir}
#
# do_union already takes a colon separated list of lower layers, so the fix is
# to hand it the whole list. With one image the result is the same as before;
# with two, the image whose name sorts last wins (overlayfs gives the leftmost
# lower layer the highest priority).
#
# The file lives in the initrd, not in the root filesystem, so a build that
# does not need stacking keeps the stock initrd.
#
# usage: scripts/patch-live-multi-image.sh TREE INITRD_OUT
#   TREE        a writable copy of the tree that has the base kernel
#   INITRD_OUT  where the patched initrd is written
#
# Needs podman (rootless) and python3.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$REPO_ROOT/scripts/lib/tool.sh"
TOOL_IMAGE=$(celestial_tool_image)
MARKER='celestial: stack every read-only image'
ANCHOR='rootfs_dir="${rootfs}${dir}"'

die() {
	echo "patch-live-multi-image: $*" >&2
	exit 1
}

[ $# -eq 2 ] || die "usage: $0 TREE INITRD_OUT"
TREE=$(cd "$1" && pwd -P) || die "no tree at $1"
OUT=$2
SCRIPT=$TREE/usr/lib/live/boot/9990-overlay.sh
[ -f "$SCRIPT" ] || die "no usr/lib/live/boot/9990-overlay.sh in $TREE"

# One exact edit, and only when the anchor is still what we expect. A newer
# live-boot that already stacks, or one that moved the line, stops the build
# instead of shipping a silently unpatched initrd.
python3 - "$SCRIPT" "$ANCHOR" "$MARKER" <<'PY'
import sys

path, anchor, marker = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, encoding="utf-8") as handle:
    text = handle.read()

if marker in text:
    print("patch-live-multi-image: already patched")
    raise SystemExit(0)

old = '\t\trootfs_dir="${rootfs}${dir}"\n'
if text.count(old) != 1:
    raise SystemExit(
        "patch-live-multi-image: expected one '%s', found %d"
        % (old.strip(), text.count(old))
    )

new = (
    "\t\t# " + marker + ": pass the whole rootfslist, so a layer over the\n"
    "\t\t# base image is part of the union too. Each lowerdir path must not\n"
    "\t\t# end in a slash: kernel 6.12 overlayfs rejects a trailing slash in\n"
    "\t\t# a colon separated lowerdir list with EINVAL. With dir=/,\n"
    "\t\t# ${dir%/} keeps the path plain while other dirs keep their prefix.\n"
    '\t\trootfs_dir=""\n'
    "\t\tfor _celestial_root in ${rootfslist}; do\n"
    '\t\t\trootfs_dir="${rootfs_dir} ${_celestial_root}${dir%/}"\n'
    "\t\tdone\n"
)
with open(path, "w", encoding="utf-8") as handle:
    handle.write(text.replace(old, new))
print("patch-live-multi-image: patched " + path)
PY

sh -n "$SCRIPT" || die "the patched script has a syntax error"
grep -q "$MARKER" "$SCRIPT" || die "the marker is not in the patched script"

KVER=$(cd "$TREE/lib/modules" && ls -1d */ | head -1)
KVER=${KVER%/}
[ -n "$KVER" ] || die "no kernel in $TREE/lib/modules"

# Celestial keeps /usr/share/fonts/Plymouth*.ttf links in the live root for
# Plymouth text after the root switch. While initramfs-tools runs its plymouth
# hook, fc-match can pick that link as the default font, and the hook's own
# ln -s .../Plymouth.ttf then fails with "File exists". Hide the links for the
# hook and put them back when this script exits; the initrd gets its own links.
FONT_BACKUP=$(mktemp -d /var/tmp/celestial-plymouth-fonts.XXXXXX) ||
	die "cannot create the font backup directory"
FONT_LINKS=
restore_font_links() {
	for link in $FONT_LINKS; do
		[ -e "$FONT_BACKUP/${link##*/}" ] && mv "$FONT_BACKUP/${link##*/}" "$link"
	done
	rmdir "$FONT_BACKUP" 2>/dev/null || true
}
trap restore_font_links EXIT
for link in "$TREE/usr/share/fonts/Plymouth.ttf" "$TREE/usr/share/fonts/Plymouth-monospace.ttf"; do
	if [ -L "$link" ]; then
		mv "$link" "$FONT_BACKUP/"
		FONT_LINKS="$FONT_LINKS $link"
	fi
done

echo "I: rebuilding the initrd for $KVER in the container"
podman run --rm --cap-add SYS_ADMIN --security-opt seccomp=unconfined \
	-v "$TREE":/tree -e KVER="$KVER" "$TOOL_IMAGE" bash -c '
	set -eu
	mount -t proc proc /tree/proc 2>/dev/null || true
	mount -t sysfs sys /tree/sys 2>/dev/null || true
	mount --bind /dev /tree/dev 2>/dev/null || true
	chroot /tree update-initramfs -u -k "$KVER" >/dev/null
	chroot /tree sh -c "
		set -e
		tmp=\$(mktemp -d)
		unmkinitramfs /boot/initrd.img-$KVER \"\$tmp\"
		f=\$(find \"\$tmp\" -name 9990-overlay.sh | head -1)
		[ -n \"\$f\" ] || { echo \"no 9990-overlay.sh in the initrd\" >&2; exit 1; }
		grep -q \"celestial: stack every read-only image\" \"\$f\" ||
			{ echo \"the initrd copy is not patched\" >&2; exit 1; }
		rm -rf \"\$tmp\"
	"
' || die "update-initramfs failed"

[ -f "$TREE/boot/initrd.img-$KVER" ] || die "no boot/initrd.img-$KVER after the rebuild"
install -D -m 0644 "$TREE/boot/initrd.img-$KVER" "$OUT"
echo "I: patched initrd: $OUT ($(stat -c %s "$OUT") bytes, kernel $KVER)"
