#!/bin/bash
# Build the static guest tools and the extra initramfs archive used by the
# read-test QEMU guests. Runs as the normal user; no root needed.
set -euo pipefail

BASE=/var/tmp/celestial-bench
WORKTREE=/home/ob/Projects/Celestial-bench
BENCH=$WORKTREE/bench
G=$BENCH/guest
OUT=$BASE/guest
LOGS=$BENCH/logs

mkdir -p "$OUT/root/bench" "$OUT/root/benchmods" "$LOGS"
gcc -static -O2 -o "$OUT/bench-reader" "$G/bench-reader.c"
gcc -static -O2 -o "$OUT/bench-manifest" "$G/bench-manifest.c"
file "$OUT/bench-reader" "$OUT/bench-manifest"

# Plain (uncompressed) erofs.ko for insmod, from the Celestial rootfs tree.
/usr/bin/xz -dc "$BASE/rootfs-user/usr/lib/modules/6.12.118+deb13-amd64/kernel/fs/erofs/erofs.ko.xz" > "$OUT/root/benchmods/erofs.ko"

# Random file list (generated once from the source tree).
python3 "$G/make-random-list.py" "$BASE/stage/rootfs" "$G/random-files.txt" "$LOGS/random-files.json"
cp "$G/random-files.txt" "$OUT/root/bench/random-files.txt"
install -m 755 "$G/bench-init" "$OUT/root/bench-init"
install -m 755 "$OUT/bench-reader" "$OUT/root/bench-reader"
install -m 755 "$OUT/bench-manifest" "$OUT/root/bench-manifest"

cd "$OUT/root"
find . -print0 | cpio --null -o --format=newc --quiet > "$OUT/extra.cpio"
cat "$BASE/iso/live/initrd.img" "$OUT/extra.cpio" > "$BASE/bench-initrd.img"
ls -l "$BASE/bench-initrd.img" "$OUT/extra.cpio"
echo "guest build complete"
