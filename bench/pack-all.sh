#!/bin/bash
# Pack the four benchmark images, one at a time, as the normal user.
# The source tree is /var/tmp/celestial-bench/stage/rootfs; its ownership was
# set inside a rootless user namespace (podman unshare), so each packer runs
# inside that same namespace and records the exact numeric owners/modes.
set -u

BASE=/var/tmp/celestial-bench
WORKTREE=/home/ob/Projects/Celestial-bench
BENCH=$WORKTREE/bench
LOGS=$BENCH/logs
IMG=$BASE/images
STAGE=$BASE/stage
EXCLUDES=$WORKTREE/config/rootfs/excludes
TREE=$STAGE/rootfs

mkdir -p "$LOGS" "$IMG"
exec > >(tee -a "$LOGS/pack-all.log") 2>&1
status() { echo "$(date -Is) $*" | tee -a "$LOGS/status.log"; }

status "=== pack-all start ==="
status "source tree: $TREE  paths=$(find "$TREE" -xdev | wc -l)  du=$(du -sb "$TREE" | cut -f1)"
chattr +C "$IMG" 2>/dev/null || true
rm -f "$IMG"/filesystem.squashfs.zstd3 "$IMG"/filesystem.erofs "$IMG"/filesystem.btrfs "$IMG"/filesystem.squashfs.xz

pack() { # name logfile -- command...
    local name=$1 log=$2; shift 2
    [ "$1" = "--" ] && shift
    status "start $name"
    python3 "$BENCH/timed_run.py" --name "$name" --log "$LOGS/$log" -- "$@"
    local rc=$?
    status "end $name rc=$rc"
    return $rc
}

# 1. SquashFS, zstd level 3, 1 MiB blocks (same block size as the release image).
pack pack-squashfs-zstd3 pack-squashfs-zstd3.log -- \
    podman unshare mksquashfs "$TREE" "$IMG/filesystem.squashfs.zstd3" \
    -comp zstd -Xcompression-level 3 -b 1M -processors 4 \
    -no-duplicates -wildcards -ef "$EXCLUDES" -noappend -no-progress
status "squashfs-zstd3 size=$(stat -c %s "$IMG/filesystem.squashfs.zstd3" 2>/dev/null || echo FAIL)"

# 2. EROFS, zstd level 3 (mkfs.erofs defaults: 4 KiB blocks, 4 worker threads).
pack pack-erofs-zstd3 pack-erofs-zstd3.log -- \
    podman unshare mkfs.erofs -z zstd,level=3 --workers=4 --preserve-mtime \
    -L Celestial-5.0.0 "$IMG/filesystem.erofs" "$TREE"
status "erofs-zstd3 size=$(stat -c %s "$IMG/filesystem.erofs" 2>/dev/null || echo FAIL)"

# 3. Btrfs image, filled without mount with mkfs.btrfs --rootdir, zstd:3,
#    one subvolume named rootfs (set as the default subvolume), shrunk to min.
status "pre-creating btrfs image file"
truncate -s 12G "$IMG/filesystem.btrfs" || exit 1
pack pack-btrfs-zstd3 pack-btrfs-zstd3.log -- \
    podman unshare mkfs.btrfs -f -r "$STAGE" --subvol default:rootfs \
    --compress zstd:3 --shrink -L Celestial-5.0.0 "$IMG/filesystem.btrfs"
status "btrfs-zstd3 size=$(stat -c %s "$IMG/filesystem.btrfs" 2>/dev/null || echo FAIL)"

# 4. SquashFS, the release xz settings (1 MiB block, x86 BCJ filter).
pack pack-squashfs-xz pack-squashfs-xz.log -- \
    podman unshare mksquashfs "$TREE" "$IMG/filesystem.squashfs.xz" \
    -comp xz -b 1M -Xbcj x86 -processors 4 \
    -no-duplicates -wildcards -ef "$EXCLUDES" -noappend -no-progress
status "squashfs-xz size=$(stat -c %s "$IMG/filesystem.squashfs.xz" 2>/dev/null || echo FAIL)"

status "=== pack-all done ==="
ls -l "$IMG"
