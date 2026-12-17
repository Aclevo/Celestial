#!/bin/bash
# Fast build path: pack the base once, then rebuild only what changed.
#
# The full build (scripts/build-iso-rootless.sh) repacks a 4.4 GB tree with
# zstd level 15 for every change: 1,199.5 s with the old xz setting on the
# benchmark machine, 234.5 s with zstd:15 (34.6 s with zstd:3). This script
# pays the tree work once, then for each change it packs only the files that
# differ and stacks them over the base at boot with overlayfs.
#
# usage: scripts/build-iso-fast.sh --make-base [--reference ISO]
#        scripts/build-iso-fast.sh --test [--change PATH]...
#        scripts/build-iso-fast.sh --release [--change PATH]...
#        scripts/build-iso-fast.sh --status
#
#   --make-base   run the full pipeline up to the tree (--tree-only), keep that
#                 tree read-only as the base, pack base.squashfs once with the
#                 release settings, prepare the binary tree, and build a test
#                 initrd whose live-boot stacks every image.
#   --test        write the layer from config/includes.chroot plus each
#                 --change path, pack it with zstd, and pack a test ISO: the
#                 base as live/00-base.squashfs, the layer as
#                 live/filesystem.squashfs.
#   --release     merge base and layer into one tree, pack it with zstd level 15
#                 exactly as the full build does, pack the release ISO and run
#                 the gates.
#   --status      print what the work directory holds.
#
# A --change PATH is a file or directory under config/includes.chroot, or a path
# inside the image, with or without a leading slash (etc/motd, /usr/bin/foo).
#
# Why the base is not a loop-mounted btrfs image: btrfs cannot be mounted by an
# unprivileged user (it is not a userns-mountable filesystem), so a loop mount
# fails inside rootless podman. The base is therefore a plain directory on the
# host filesystem, read by path, with its files set read-only. A btrfs subvolume
# was measured and rejected: an unprivileged user can create one but cannot
# delete it (EPERM without user_subvol_rm_allowed), so a rebuild of the base
# would leave an undeletable tree behind. On btrfs the copies are reflinks, so
# the merge costs metadata only.
#
# Limits, by design:
#   - a change can add or edit a file, never delete one: a lower layer of an
#     overlay cannot carry a whiteout. The release merge refuses a deletion.
#   - a fast build does not re-run the hooks and does not change the package
#     set. After a change to scripts, lists, hooks or packages, run --make-base.
#   - the test ISO carries a two-entry unpackfs.conf (base, then layer) so the
#     Calamares install unpacks both images. The release ISO keeps the stock
#     single-entry file.
#
# Needs, without root: podman (mksquashfs, xorriso, the chroot), bsdtar,
# unsquashfs, rsync, python3, btrfs-progs.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO_ROOT"

mkdir -p "${CELESTIAL_FAST_WORK:-$REPO_ROOT/.fast-build}"
WORK=$(cd "${CELESTIAL_FAST_WORK:-$REPO_ROOT/.fast-build}" && pwd)
CONTAINER_IMAGE=${CELESTIAL_BUILD_IMAGE:-debian:13.8}
REFERENCE=${CELESTIAL_REFERENCE_ISO:-$REPO_ROOT/iso/celestial-5.2-rootless-amd64.iso}
PROCESSORS=$(nproc 2>/dev/null || echo 2)
MODE=
CHANGES=()

BASE=$WORK/base
BASEPATHS=$WORK/base.paths
BASEMODES=$WORK/base.modes
BASESQ=$WORK/base.squashfs
BASEBIN=$WORK/base.binary
BASEINITRD=$WORK/base.initrd-test.img
LAYER=$WORK/layer
LAYERSQ=$WORK/layer.squashfs
TESTBIN=$WORK/test.binary
MERGE=$WORK/merge
MERGESQ=$WORK/merge.squashfs
RELBIN=$WORK/rel.binary

VERSION=$(grep -oP '(?<=^CELESTIAL_VERSION \?= ).*' Makefile 2>/dev/null || echo 5.2)
VERSION=${VERSION:-5.2}
TEST_ISO=$REPO_ROOT/iso/celestial-${VERSION}-rootless-amd64-test.iso
RELEASE_ISO=$REPO_ROOT/iso/celestial-${VERSION}-rootless-amd64.iso

die() {
	echo "build-iso-fast: $*" >&2
	exit 1
}
STEP() { echo "I: $*"; }
now() { date +%s; }

usage() {
	awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"
}

while [ $# -gt 0 ]; do
	case $1 in
	--make-base) MODE=base ;;
	--test) MODE=test ;;
	--release) MODE=release ;;
	--status) MODE=status ;;
	--reference)
		REFERENCE=${2:?--reference needs a value}
		shift
		;;
	--change)
		CHANGES+=("${2:?--change needs a value}")
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	*) die "unknown argument: $1" ;;
	esac
	shift
done
[ -n "$MODE" ] || {
	usage
	die "choose --make-base, --test, --release or --status"
}

for cmd in podman rsync python3; do
	command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' is required"
done

# ---------------------------------------------------------------- the pieces

# pack_tree SRC OUT COMP [LEVEL [MODES]]
# LEVEL empty means "no -Xcompression-level". MODES names a "mode path" file to
# take the modes from instead of the tree: the base guard clears the write bits,
# so the base tree's own modes are not what the image should ship.
pack_tree() {
	local src=$1 out=$2 comp=$3 level=${4:-} modes=${5:-}
	local tag special allfile plist modefile start idroot
	tag=_pack.$(basename "$out")
	special=$WORK/pseudo-special.$(basename "$out").list
	allfile=$WORK/pseudo-all.$(basename "$out").list
	plist=$WORK/pseudo.$(basename "$out").list
	modefile=$WORK/modes.$(basename "$out").txt
	# The layer carries only changed files, so its /etc/passwd and /etc/group
	# were pruned earlier. Take the ids from the base tree in that case.
	idroot=$src
	[ -f "$idroot/etc/passwd" ] || idroot=$BASE
	[ -f "$idroot/etc/group" ] || idroot=$BASE

	# The owners come from the tree's own /etc/passwd and /etc/group. Every path
	# gets uid 0 gid 0, and the paths of config/special-modes.list get their real
	# owner and mode, the same rule the full build uses.
	: >"$special"
	while read -r path mode owner group; do
		[ -e "$src$path" ] || continue
		uid=$(awk -F: -v n="$owner" '$1 == n { print $3; exit }' "$idroot/etc/passwd")
		gid=$(awk -F: -v n="$group" '$1 == n { print $3; exit }' "$idroot/etc/group")
		[ -n "$uid" ] && [ -n "$gid" ] || die "no id for $owner:$group of $path"
		printf '%s m %s %s %s\n' "$path" "$mode" "$uid" "$gid" >>"$special"
	done <config/special-modes.list
	if [ -n "$modes" ]; then
		cp -f "$modes" "$modefile"
	else
		find "$src" -mindepth 1 -printf '%m %P\n' >"$modefile"
	fi
	awk -v OFS=' ' '
		FNR == NR { seen[$1] = 1; next }
		{
			path = $0
			sub(/^[0-9]+ /, "", path)
			if (("/" path) in seen) next
			# mksquashfs cannot read a path with a space in a pseudo list.
			if (path ~ / /) next
			print "/" path, "m", substr($0, 1, index($0, " ") - 1), 0, 0
		}' <(cut -d' ' -f1 "$special") "$modefile" >"$allfile"
	cat "$special" "$allfile" | awk '$(NF - 3) == "m"' >"$plist"

	local level_option=""
	[ -z "$level" ] || level_option="-Xcompression-level $level"
	STEP "packing $(basename "$out") with $comp${level_option:+ $level_option}"
	start=$(now)
	podman run --rm \
		-v "$src":/src:ro -v "$WORK":/out \
		-v "$REPO_ROOT/config/rootfs/excludes":/excludes:ro \
		-v "$plist":/pseudo:ro \
		"$CONTAINER_IMAGE" bash -c "
			set -eu
			DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1
			DEBIAN_FRONTEND=noninteractive apt-get install -y -qq squashfs-tools >/dev/null 2>&1
			nice -n 17 mksquashfs /src /out/$tag \
				-comp $comp $level_option \
				-processors $PROCESSORS -no-duplicates \
				-wildcards -ef /excludes \
				-pf /pseudo -noappend -no-progress >/dev/null"
	mv -f "$WORK/$tag" "$out"
	STEP "packed $(basename "$out") in $(($(now) - start))s: $(stat -c %s "$out") bytes"
}

release_compression() {
	COMPRESSION_TYPE=$(sed -n 's/.*--chroot-squashfs-compression-type "\(.*\)" .*/\1/p' auto/config)
	COMPRESSION_LEVEL=$(sed -n 's/.*--chroot-squashfs-compression-level \([0-9]*\) .*/\1/p' auto/config)
	[ -n "$COMPRESSION_TYPE" ] || die "no --chroot-squashfs-compression-type in auto/config"
}

remove_tree() {
	local path=$1
	[ -e "$path" ] || [ -L "$path" ] || return 0
	chmod -R u+w "$path" 2>/dev/null || true
	rm -rf "$path"
}

copy_tree() {
	local src=$1 dest=$2
	# The binary tree comes out of an ISO, so its directories are read-only and
	# a plain rm -rf cannot empty them again.
	remove_tree "$dest"
	mkdir -p "$dest"
	cp -a --reflink=auto "$src/." "$dest"/ 2>/dev/null ||
		cp -a "$src/." "$dest"/
}

prepare_binary() {
	local dest=$1
	copy_tree "$BASEBIN" "$dest"
	# live/ is the one directory the ISO trees rewrite, the same one the full
	# build makes writable after it unpacks the reference ISO.
	chmod -R u+w "$dest/live"
}

pack_iso() {
	local binary=$1 out=$2 start
	mkdir -p "$(dirname "$out")"
	STEP "packing $(basename "$out")"
	start=$(now)
	podman run --rm -v "$binary":/binary:ro -v "$(dirname "$out")":/iso \
		"$CONTAINER_IMAGE" bash -c "
			set -eu
			DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1
			DEBIAN_FRONTEND=noninteractive apt-get install -y -qq xorriso isolinux >/dev/null 2>&1
			xorriso -as mkisofs -R -r -J -joliet-long -l -cache-inodes -iso-level 3 \
				-isohybrid-mbr /usr/lib/ISOLINUX/isohdpfx.bin -partition_offset 16 \
				-A 'Celestial Linux $VERSION (Debian 13.8)' \
				-p 'Celestial Linux $VERSION (Debian 13.8)' \
				-publisher 'Celestial Linux $VERSION (Debian 13.8)' \
				-V 'Celestial-$VERSION' \
				-b isolinux/isolinux.bin -c isolinux/boot.cat -no-emul-boot \
				-boot-load-size 4 -boot-info-table -eltorito-alt-boot \
				-e boot/grub/efi.img -no-emul-boot -isohybrid-gpt-basdat \
				-isohybrid-apm-hfsplus -o /iso/$(basename "$out") /binary"
	chmod a+r "$out"
	STEP "ISO $(basename "$out") in $(($(now) - start))s: $(stat -c %s "$out") bytes"
}

kernel_version() {
	(cd "$BASE/lib/modules" && ls -1d */ | head -1) | sed 's|/$||'
}

need_base() {
	[ -d "$BASE" ] || die "no base tree at $BASE: run --make-base first"
	[ -f "$BASESQ" ] || die "no $BASESQ: run --make-base first"
	[ -d "$BASEBIN" ] || die "no $BASEBIN: run --make-base first"
	[ -f "$BASEINITRD" ] || die "no $BASEINITRD: run --make-base first"
}

# --------------------------------------------------------------- the layer

# One --change path becomes a path in the layer. A path under
# config/includes.chroot keeps its place in the image; anything else is already
# an image path.
layer_add() {
	local src=$1 dest
	case $src in
	config/includes.chroot/*) dest=${src#config/includes.chroot} ;;
	config/includes.chroot) dest="" ;;
	/*) dest=$src ;;
	*) [ -e "$BASE/$src" ] || die "'$src' is neither under config/includes.chroot nor in the base tree"
		dest=/$src ;;
	esac
	if [ -z "$dest" ]; then
		rsync -a "$src"/ "$LAYER"/
		return 0
	fi
	mkdir -p "$LAYER$(dirname "$dest")"
	if [ -d "$src" ]; then
		mkdir -p "$LAYER$dest"
		rsync -a "$src"/ "$LAYER$dest"/
	else
		cp -a "$src" "$LAYER$dest"
	fi
}

# Keep only what differs from the base: same content and mode as the base file
# means the layer does not need it. The mode comes from base.modes, not from the
# base tree, because the read-only guard cleared the write bits there.
layer_prune() {
	local counts
	counts=$(python3 - "$LAYER" "$BASE" "$BASEMODES" <<'PYPRUNE'
import filecmp
import os
import stat
import sys

layer, base, modes_path = sys.argv[1], sys.argv[2], sys.argv[3]
modes = {}
with open(modes_path, encoding="utf-8") as handle:
    for line in handle:
        mode, _, path = line.rstrip("\n").partition(" ")
        modes[path] = mode

kept = 0
dropped = 0
for root, _dirs, files in os.walk(layer):
    for name in files:
        path = os.path.join(root, name)
        rel = os.path.relpath(path, layer)
        base_path = os.path.join(base, rel)
        base_mode = modes.get(rel)

        if base_mode is None or not os.path.lexists(base_path):
            kept += 1
            continue

        if os.path.islink(path):
            if os.path.islink(base_path) and os.readlink(path) == os.readlink(base_path):
                os.unlink(path)
                dropped += 1
            else:
                kept += 1
            continue

        if (
            not os.path.islink(base_path)
            and format(stat.S_IMODE(os.stat(path).st_mode), "o")
            == format(int(base_mode, 8), "o")
            and filecmp.cmp(path, base_path, shallow=False)
        ):
            os.unlink(path)
            dropped += 1
            continue
        kept += 1

print("%d %d" % (kept, dropped))
PYPRUNE
)
	LAYER_FILES=${counts%% *}
	STEP "layer: ${counts%% *} changed paths kept, ${counts##* } identical to the base dropped"
}

build_layer() {
	local test_conf=${1:-}
	rm -rf "$LAYER"
	mkdir -p "$LAYER"
	layer_add config/includes.chroot
	local change
	for change in ${CHANGES[@]+"${CHANGES[@]}"}; do
		[ -e "$change" ] || die "no such path: $change"
		layer_add "$change"
	done
	if [ -n "$test_conf" ]; then
		# The test ISO stacks two images, and unpackfs unpacks one file. This
		# entry list unpacks the base first, then the layer over it. It lives in
		# the layer, so the release image keeps the stock single-entry file.
		mkdir -p "$LAYER/etc/calamares/modules"
		cat >"$LAYER/etc/calamares/modules/unpackfs.conf" <<'CONF'
---
# Test image only: live-boot stacks live/00-base.squashfs and
# live/filesystem.squashfs, so the install unpacks both, base first.
unpack:
    - source: "/run/live/medium/live/00-base.squashfs"
      sourcefs: "squashfs"
      destination: ""
    - source: "/run/live/medium/live/filesystem.squashfs"
      sourcefs: "squashfs"
      destination: ""
CONF
	fi
	layer_prune
}

# ------------------------------------------------------------------ modes

cmd_make_base() {
	local start total
	total=$(now)
	[ -f "$REFERENCE" ] || die "no reference ISO at $REFERENCE"

	if [ -e "$BASE" ] || [ -e "$BASEBIN" ] || [ -e "$WORK/work" ]; then
		STEP "removing the old base"
		remove_tree "$BASE"
		remove_tree "$BASEBIN"
		remove_tree "$WORK/work"
	fi

	STEP "building the base tree (the full pipeline, without the pack)"
	start=$(now)
	./scripts/build-iso-rootless.sh --reference "$REFERENCE" \
		--work "$WORK/work" --tree-only
	STEP "base tree built in $(($(now) - start))s"

	# The test initrd stacks two images. The patch is made on the writable tree
	# and taken back out after the initrd is built, so the base tree and the
	# release image keep the stock live-boot script.
	STEP "building the test initrd"
	start=$(now)
	local overlay=$WORK/work/rootfs/usr/lib/live/boot/9990-overlay.sh
	cp -f "$overlay" "$WORK/9990-overlay.sh.stock"
	./scripts/patch-live-multi-image.sh "$WORK/work/rootfs" "$BASEINITRD"
	cp -f "$WORK/9990-overlay.sh.stock" "$overlay"
	! grep -q 'celestial: stack every read-only image' "$overlay" ||
		die "the stock live-boot script did not come back"
	STEP "test initrd built in $(($(now) - start))s"

	STEP "keeping the base tree"
	start=$(now)
	mv "$WORK/work/rootfs" "$BASE"
	(cd "$BASE" && find . -mindepth 1 | sed 's|^\./||' | LC_ALL=C sort) >"$BASEPATHS"
	# The modes are recorded here, before the read-only guard below clears the
	# write bits: the pack reads the modes from the tree, and the guard must not
	# change what the image ships. A release merge puts them back from this file.
	(cd "$BASE" && find . -mindepth 1 -printf '%m %P\n' | LC_ALL=C sort -k2) >"$BASEMODES"
	STEP "base tree kept in $(($(now) - start))s: $(wc -l <"$BASEPATHS") paths, $(du -sb "$BASE" | cut -f1) bytes"

	release_compression
	pack_tree "$BASE" "$BASESQ" "$COMPRESSION_TYPE" "$COMPRESSION_LEVEL"

	STEP "freezing the base"
	find "$BASE" -type f -exec chmod a-w {} +
	STEP "base frozen: files are read-only, $BASEMODES holds the modes to put back"

	STEP "preparing the binary tree"
	start=$(now)
	mv "$WORK/work/binary" "$BASEBIN"
	cp -f "$BASESQ" "$BASEBIN/live/filesystem.squashfs"
	(cd "$BASEBIN" && sh "$REPO_ROOT/config/hooks/normal/0900-remove-large-firmware.hook.binary")
	./scripts/prepare-calamares.sh binary "$BASEBIN"
	rm -rf "$WORK/work"
	STEP "binary tree ready in $(($(now) - start))s"

	STEP "base ready in $(($(now) - total))s"
}

cmd_test() {
	need_base
	local total start
	total=$(now)

	build_layer test
	[ "${LAYER_FILES:-0}" -gt 0 ] || die "the layer is empty"
	pack_tree "$LAYER" "$LAYERSQ" "zstd -b 1M" 15

	STEP "preparing the test ISO tree"
	prepare_binary "$TESTBIN"
	ln -f "$BASESQ" "$TESTBIN/live/00-base.squashfs" 2>/dev/null ||
		cp -f "$BASESQ" "$TESTBIN/live/00-base.squashfs"
	ln -f "$LAYERSQ" "$TESTBIN/live/filesystem.squashfs" 2>/dev/null ||
		cp -f "$LAYERSQ" "$TESTBIN/live/filesystem.squashfs"
	local kver
	kver=$(kernel_version)
	cp -f "$BASEINITRD" "$TESTBIN/live/initrd.img"
	cp -f "$BASEINITRD" "$TESTBIN/live/initrd.img-$kver"

	pack_iso "$TESTBIN" "$TEST_ISO"
	STEP "test build ready in $(($(now) - total))s: $TEST_ISO"
}

cmd_release() {
	need_base
	local total start missing
	total=$(now)

	build_layer      # a release needs no layer image, only the merged tree

	release_compression
	if [ "${LAYER_FILES:-0}" -eq 0 ]; then
		# Nothing changed: the base image was packed from this very tree with
		# the release settings, so it is the release image. No copy, no pack.
		STEP "the layer is empty: the release is the base image, packed at base time"
		cp -f "$BASESQ" "$MERGESQ"
		prepare_binary "$RELBIN"
		rm -f "$RELBIN/live/00-base.squashfs"
		cp -f "$MERGESQ" "$RELBIN/live/filesystem.squashfs"
		pack_iso "$RELBIN" "$RELEASE_ISO"
		STEP "running the ten gates"
		./scripts/check-special-modes.sh "$RELBIN/live/filesystem.squashfs"
		./scripts/check-package-manifest.sh "$RELBIN/live/filesystem.squashfs" "$RELBIN/live/filesystem.packages"
		./scripts/check-image-hygiene.sh "$RELBIN/live/filesystem.squashfs"
		./scripts/check-desktop-entries.sh "$RELBIN/live/filesystem.squashfs"
		./scripts/check-fast-startup.sh "$RELBIN/live/filesystem.squashfs"
		./scripts/check-recovery-mode.sh "$RELBIN/live/filesystem.squashfs"
		./scripts/check-crash-ui.sh "$RELBIN/live/filesystem.squashfs"
		./scripts/check-restart-options.sh "$RELBIN/live/filesystem.squashfs"
		./scripts/check-boot-guard.sh "$RELBIN/live/filesystem.squashfs"
		./scripts/check-pre-update-snapshot.sh "$RELBIN/live/filesystem.squashfs"
		STEP "release build ready in $(($(now) - total))s: $RELEASE_ISO"
		return 0
	fi

	STEP "merging base and layer"
	start=$(now)
	copy_tree "$BASE" "$MERGE"
	# The base guard cleared the write bits of every file; this puts the exact
	# modes back, so the merge packs what a full build would.
	python3 - "$BASEMODES" "$MERGE" <<'PYMODES'
import os
import sys

modes, root = sys.argv[1], sys.argv[2]
count = 0
with open(modes, encoding="utf-8") as handle:
    for line in handle:
        mode, _, path = line.rstrip("\n").partition(" ")
        full = os.path.join(root, path)
        # Linux cannot chmod a symlink; its mode is always 0777. Python 3.14
        # also raises NotImplementedError for follow_symlinks=False here.
        if os.path.islink(full):
            continue
        try:
            os.chmod(full, int(mode, 8))
        except (OSError, NotImplementedError):
            continue
        count += 1
print("I: modes restored for %d paths" % count)
PYMODES
	rsync -aH --numeric-ids "$LAYER"/ "$MERGE"/
	(cd "$MERGE" && find . -mindepth 1 | sed 's|^\./||' | LC_ALL=C sort) >"$WORK/merge.paths"
	missing=$(LC_ALL=C comm -23 "$BASEPATHS" "$WORK/merge.paths" | head -5)
	[ -z "$missing" ] ||
		die "the layer cannot delete a base path; a full build is needed for: $missing"
	STEP "merged in $(($(now) - start))s: $(wc -l <"$WORK/merge.paths") paths"

	pack_tree "$MERGE" "$MERGESQ" "$COMPRESSION_TYPE" "$COMPRESSION_LEVEL"

	STEP "preparing the release ISO tree"
	prepare_binary "$RELBIN"
	rm -f "$RELBIN/live/00-base.squashfs"
	cp -f "$MERGESQ" "$RELBIN/live/filesystem.squashfs"

	pack_iso "$RELBIN" "$RELEASE_ISO"

	STEP "running the ten gates"
	./scripts/check-special-modes.sh "$RELBIN/live/filesystem.squashfs"
	./scripts/check-package-manifest.sh "$RELBIN/live/filesystem.squashfs" "$RELBIN/live/filesystem.packages"
	./scripts/check-image-hygiene.sh "$RELBIN/live/filesystem.squashfs"
	./scripts/check-desktop-entries.sh "$RELBIN/live/filesystem.squashfs"
	./scripts/check-fast-startup.sh "$RELBIN/live/filesystem.squashfs"
	./scripts/check-recovery-mode.sh "$RELBIN/live/filesystem.squashfs"
	./scripts/check-crash-ui.sh "$RELBIN/live/filesystem.squashfs"
	./scripts/check-restart-options.sh "$RELBIN/live/filesystem.squashfs"
	./scripts/check-boot-guard.sh "$RELBIN/live/filesystem.squashfs"
	./scripts/check-pre-update-snapshot.sh "$RELBIN/live/filesystem.squashfs"

	STEP "release build ready in $(($(now) - total))s: $RELEASE_ISO"
}

cmd_status() {
	local f
	for f in "$BASE" "$BASEPATHS" "$BASESQ" "$BASEBIN" "$BASEINITRD" "$LAYERSQ" "$TEST_ISO" "$RELEASE_ISO"; do
		if [ -e "$f" ]; then
			printf 'present  %-40s %s\n' "${f#"$REPO_ROOT"/}" \
				"$(du -sb "$f" | cut -f1) bytes"
		else
			printf 'missing  %s\n' "${f#"$REPO_ROOT"/}"
		fi
	done
}

case $MODE in
base) cmd_make_base ;;
test) cmd_test ;;
release) cmd_release ;;
status) cmd_status ;;
esac
