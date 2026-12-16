#!/bin/bash
# Pack the Celestial live rootfs with SquashFS zstd at several levels, one at
# a time, as the normal user. Same settings as bench/pack-all.sh.
set -u

BASE=/var/tmp/celestial-bench
WORKTREE=/home/ob/Projects/Celestial-bench
BENCH=$WORKTREE/bench
OUT=$BENCH/zstd-levels
IMG=$BASE/zstd-levels/images
TREE=$BASE/stage/rootfs
EXCLUDES=$WORKTREE/config/rootfs/excludes
LEVELS="${LEVELS:-3 6 9 12 15 19 22}"

mkdir -p "$OUT" "$IMG"
chattr +C "$IMG" 2>/dev/null || true

for level in $LEVELS; do
    name="pack-squashfs-zstd$level"
    img="$IMG/filesystem.squashfs.zstd$level"
    rm -f "$img"
    before="$(cat /proc/loadavg)"
    echo "$(date -Is) $name START load=$before top=$(ps -eo pcpu=,comm= --sort=-pcpu | head -4 | tr '\n' ';')" | tee -a "$OUT/pack-run.log"

    # Sample host load and top CPU users every 10 s during this pack only.
    (
        while true; do
            sleep 10
            echo "$(date -Is) $(cat /proc/loadavg) top=$(ps -eo pcpu=,comm= --sort=-pcpu | head -5 | tr '\n' ';')"
        done
    ) > "$OUT/load-$name.log" &
    sampler=$!

    python3 "$BENCH/timed_run.py" --name "$name" --log "$OUT/$name.log" \
        --timings "$OUT/timings.jsonl" -- \
        podman unshare mksquashfs "$TREE" "$img" \
        -comp zstd -Xcompression-level "$level" -b 1M -processors 4 \
        -no-duplicates -wildcards -ef "$EXCLUDES" -noappend -no-progress
    rc=$?

    pkill -P "$sampler" 2>/dev/null
    kill "$sampler" 2>/dev/null
    wait "$sampler" 2>/dev/null

    after="$(cat /proc/loadavg)"
    size="$(stat -c %s "$img" 2>/dev/null || echo 0)"
    echo "$(date -Is) $name END rc=$rc size=$size load=$after top=$(ps -eo pcpu=,comm= --sort=-pcpu | head -4 | tr '\n' ';')" | tee -a "$OUT/pack-run.log"

    python3 - "$OUT/results.jsonl" "$level" "$name" "$rc" "$size" "$before" "$after" <<'PY'
import json, sys, datetime
out, level, name, rc, size, before, after = sys.argv[1:]
rec = {
    'level': int(level),
    'name': name,
    'exit': int(rc),
    'image_bytes': int(size),
    'load_before_1_5_15': [float(x) for x in before.split()[:3]],
    'load_after_1_5_15': [float(x) for x in after.split()[:3]],
    'time': datetime.datetime.now().isoformat(timespec='seconds'),
}
with open(out, 'a') as f:
    f.write(json.dumps(rec) + '\n')
PY
done

echo "$(date -Is) === pack-levels done ===" | tee -a "$OUT/pack-run.log"
