#!/bin/bash
# Build small boot-test ISOs for the format images, as the normal user.
set -euo pipefail
BASE=/var/tmp/celestial-bench
WORKTREE=/home/ob/Projects/Celestial-bench
BENCH=$WORKTREE/bench
IMG=$BASE/images
DIR=$BASE/boot-isos
LOGS=$BENCH/logs
mkdir -p "$DIR" "$LOGS"
chattr +C "$DIR" 2>/dev/null || true

mkiso() { # name image filename
    local name=$1 image=$2 fname=$3
    local stage=$DIR/stage-$name
    rm -rf "$stage" "$DIR/$name.iso"
    mkdir -p "$stage/live"
    ln "$image" "$stage/live/$fname"
    xorriso -as mkisofs -R -r -J -joliet-long -l -iso-level 3 \
        -V "Celestial-bench-$name" -o "$DIR/$name.iso" "$stage" \
        > "$LOGS/mkiso-$name.log" 2>&1
    rm -rf "$stage"
    echo "$name $(stat -c %s "$DIR/$name.iso")"
}

# Release ISO copy on the same NOCOW directory as the variant ISOs (storage
# condition for the boot tests).
if [ ! -f "$DIR/release.iso" ]; then
    cp /home/ob/Projects/Celestial/iso/celestial-5.0.0-rootless-amd64.iso "$DIR/release.iso"
    echo "release $(stat -c %s "$DIR/release.iso")"
fi
[ -f "$IMG/filesystem.squashfs.zstd3" ] && mkiso zstd3 "$IMG/filesystem.squashfs.zstd3" filesystem.squashfs
[ -f "$IMG/filesystem.erofs" ] && mkiso erofs-natural "$IMG/filesystem.erofs" filesystem.erofs
[ -f "$IMG/filesystem.erofs" ] && mkiso erofs-renamed "$IMG/filesystem.erofs" filesystem.squashfs
[ -f "$IMG/filesystem.btrfs" ] && mkiso btrfs-natural "$IMG/filesystem.btrfs" filesystem.btrfs
[ -f "$IMG/filesystem.btrfs" ] && mkiso btrfs-renamed "$IMG/filesystem.btrfs" filesystem.squashfs
ls -l "$DIR"/*.iso
