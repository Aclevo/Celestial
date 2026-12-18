#!/bin/bash
# Check a stacked Celestial ISO tree: all layers, the patched initrd, the
# unpackfs list, and the ten gates against the extracted stacked view.
#
# usage: scripts/check-stacked-set.sh BINARY_DIR
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO_ROOT"
. "$REPO_ROOT/scripts/lib/tool.sh"

BIN=${1:?usage: check-stacked-set.sh BINARY_DIR}
BIN=$(cd "$BIN" && pwd -P)
LAYERS=(00-base 10-kernel 20-firmware 30-desktop 40-apps 50-celestial 60-state)
TOOL_IMAGE=$(celestial_tool_image)
STEP() { echo "I: $*"; }
die() { echo "check-stacked-set: $*" >&2; exit 1; }

[ ! -e "$BIN/live/filesystem.squashfs" ] ||
	die "a stacked ISO must not also carry live/filesystem.squashfs"
for name in "${LAYERS[@]}"; do
	[ -f "$BIN/live/$name.squashfs" ] || die "missing live/$name.squashfs"
done
[ -f "$BIN/live/initrd.img" ] || die "missing live/initrd.img"
# The initrd is a set of cpio archives; verify the patched overlay inside it.
tmp=$(mktemp -d "${CELESTIAL_CHECK_TMP:-/var/tmp}/celestial-stacked.XXXXXX")
cleanup() { rm -rf "$tmp"; }
trap cleanup EXIT
python3 scripts/layer-tools.py verify-initrd "$BIN/live/initrd.img" \
	'celestial: stack every read-only image' >/dev/null ||
	die "live/initrd.img is not patched to stack images"
# Regression: the patched initrd must build lowerdir paths without a trailing
# slash. Kernel 6.12 overlayfs rejects them with EINVAL, which panics the live
# boot before the overlay mount.
python3 scripts/layer-tools.py verify-overlay-stack "$BIN/live/initrd.img" >/dev/null ||
	die "live/initrd.img does not build a valid stacked lowerdir list"

layer_args=()
for name in "${LAYERS[@]}"; do
	layer_args+=("$BIN/live/$name.squashfs")
done
STEP_DIR=$tmp/root
python3 scripts/layer-tools.py extract-stacked "$STEP_DIR" "${layer_args[@]}"

kver=$(ls -1d "$STEP_DIR"/usr/lib/modules/*/ 2>/dev/null | head -n1 | xargs -r basename)
[ -n "$kver" ] || die "the stacked view has no kernel modules"
[ -f "$STEP_DIR/boot/vmlinuz-$kver" ] ||
	die "the stacked view has no /boot/vmlinuz-$kver"
[ -f "$STEP_DIR/boot/initrd.img-$kver" ] ||
	die "the stacked view has no /boot/initrd.img-$kver"

UNPACK=$STEP_DIR/etc/calamares/modules/unpackfs.conf
[ -f "$UNPACK" ] || die "the stacked view has no unpackfs.conf"
for name in "${LAYERS[@]}"; do
	grep -q "/run/live/medium/live/$name.squashfs" "$UNPACK" ||
		die "unpackfs.conf does not list $name.squashfs"
done

python3 scripts/layer-tools.py pseudo "$STEP_DIR" "$tmp/pseudo" \
	--modes config/special-modes.list --idroot "$STEP_DIR"
STEP "packing a temporary gate squashfs (zstd level 3)"
podman run --rm -v "$STEP_DIR":/src:ro -v "$tmp":/out \
	-v "$REPO_ROOT/config/rootfs/excludes":/excludes:ro \
	-v "$tmp/pseudo":/pseudo:ro "$TOOL_IMAGE" bash -c "
		set -eu
		mksquashfs /src /out/gate.squashfs -comp zstd -Xcompression-level 3 \
			-processors \"\$(nproc)\" -no-duplicates -wildcards -ef /excludes \
			-pf /pseudo -noappend -no-progress" >/dev/null
GATE=$tmp/gate.squashfs
MANIFEST=$BIN/live/filesystem.packages
[ -f "$MANIFEST" ] || die "missing live/filesystem.packages"

STEP "running the ten gates on the extracted stacked view"
./scripts/check-special-modes.sh "$GATE"
./scripts/check-package-manifest.sh "$GATE" "$MANIFEST"
./scripts/check-image-hygiene.sh "$GATE"
./scripts/check-desktop-entries.sh "$GATE"
./scripts/check-fast-startup.sh "$GATE"
./scripts/check-recovery-mode.sh "$GATE"
./scripts/check-crash-ui.sh "$GATE"
./scripts/check-restart-options.sh "$GATE"
./scripts/check-boot-guard.sh "$GATE"
./scripts/check-pre-update-snapshot.sh "$GATE"
echo "check-stacked-set: OK (${#LAYERS[@]} layers, patched initrd, ordered unpackfs, ten gates)"
