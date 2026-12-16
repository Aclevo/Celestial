#!/usr/bin/env python3
"""Measure boot time and random-read time for one SquashFS zstd level.

Uses the same methods as the first benchmark:
- boot-time.py: QEMU/KVM boot of a minimal ISO to Plasma ready (two runs).
- run-guest style QEMU guest: 1000 random small files, cache dropped, cache=none.
All logs are kept under bench/zstd-levels/.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time

BASE = '/var/tmp/celestial-bench'
WORKTREE = '/home/ob/Projects/Celestial-bench'
BENCH = os.path.join(WORKTREE, 'bench')
OUT = os.path.join(BENCH, 'zstd-levels')
LOGS_FIRST = os.path.join(BENCH, 'logs')
BOOTDIR = os.path.join(BASE, 'zstd-levels', 'boot-isos')
VMLINUZ = os.path.join(BASE, 'iso/live/vmlinuz')
INITRD = os.path.join(BASE, 'bench-initrd.img')


def make_iso(name, image):
    stage = os.path.join(BOOTDIR, 'stage-' + name)
    iso = os.path.join(BOOTDIR, name + '.iso')
    if os.path.isdir(stage):
        shutil.rmtree(stage)
    if os.path.exists(iso):
        os.unlink(iso)
    os.makedirs(os.path.join(stage, 'live'))
    os.link(image, os.path.join(stage, 'live', 'filesystem.squashfs'))
    with open(os.path.join(OUT, 'mkiso-%s.log' % name), 'w') as f:
        subprocess.run([
            'xorriso', '-as', 'mkisofs', '-R', '-r', '-J', '-joliet-long', '-l',
            '-iso-level', '3', '-V', 'Celestial-bench-' + name,
            '-o', iso, stage,
        ], stdout=f, stderr=subprocess.STDOUT, check=True)
    shutil.rmtree(stage)
    return iso


def boot_once(run_name, iso):
    subprocess.run([
        sys.executable, os.path.join(BENCH, 'boot-time.py'),
        '--name', run_name, '--iso', iso,
    ])
    # boot-time.py writes to bench/logs; copy raw logs into bench/zstd-levels.
    for ext in ('json', 'log', 'out'):
        src = os.path.join(LOGS_FIRST, 'boot-%s.%s' % (run_name, ext))
        if os.path.exists(src):
            shutil.copy2(src, os.path.join(OUT, 'boot-%s.%s' % (run_name, ext)))
    jp = os.path.join(OUT, 'boot-%s.json' % run_name)
    if os.path.exists(jp):
        return json.load(open(jp))
    return {'name': run_name, 'desktop_ready': False, 'failure': 'no json'}


def parse_meminfo(text):
    out = {}
    for line in text.splitlines():
        m = re.match(r'^([A-Za-z()_]+):\s+(\d+) kB', line.strip())
        if m:
            out[m.group(1)] = int(m.group(2)) * 1024
    return out


def parse_guest_log(log):
    txt = open(log, errors='replace').read()
    res = {}
    m = re.search(r'BENCH_INIT fs=(\S+)', txt)
    res['guest_fs'] = m.group(1) if m else None
    m = re.search(r'MOUNT_RC=(\d+)', txt)
    res['mount_rc'] = int(m.group(1)) if m else None
    for key in ('RANDOM_FILES', 'RANDOM_BYTES', 'RANDOM_ERRORS'):
        m = re.search(key + r'=(\d+)', txt)
        if m:
            res[key.lower()] = int(m.group(1))
    for key in ('RANDOM_SECONDS', 'RANDOM_AVG_MS'):
        m = re.search(key + r'=([0-9.]+)', txt)
        if m:
            res[key.lower()] = float(m.group(1))
    m = re.search(r'=== MANIFEST ===(.*?)(?=\r?\n=== MOUNT ===)', txt, re.S)
    if m:
        body = m.group(1)
        mm = re.search(r'([0-9a-f]{64})\s', body)
        if mm:
            res['manifest_sha256'] = mm.group(1)
        mc = re.search(r'(?m)^(\d+)\r?$', body)
        if mc:
            res['manifest_lines'] = int(mc.group(1))
    res['type_counts'] = dict(re.findall(r'TYPE_COUNT (\S+) (\d+)', txt))
    res['mounted_line'] = None
    m = re.search(r'=== MOUNT ===\r?\n(.*?)\r?\n', txt)
    if m:
        res['mounted_line'] = m.group(1).strip()
    res['bench_end'] = 'BENCH_END' in txt
    # Mount memory deltas, as in the first benchmark.
    blocks = {}
    for marker in ('MEMINFO_BASELINE', 'MEMINFO_MOUNTED', 'MEMINFO_MOUNTED_DROPPED'):
        m = re.search(r'=== ' + marker + r' ===\r?\n(.*?)(?=\r?\n=== |\r?\nRANDOM_)', txt, re.S)
        if m:
            blocks[marker] = parse_meminfo(m.group(1))
    if 'MEMINFO_BASELINE' in blocks and 'MEMINFO_MOUNTED' in blocks:
        b, c = blocks['MEMINFO_BASELINE'], blocks['MEMINFO_MOUNTED']
        res['mem_mount_used_mib'] = round((b.get('MemAvailable', 0) - c.get('MemAvailable', 0)) / 1048576.0, 2)
        res['slab_delta_bytes'] = c.get('Slab', 0) - b.get('Slab', 0)
    return res


def guest_random_read(name, image, guestfs='squashfs', timeout=180):
    log = os.path.join(OUT, 'guest-%s.log' % name)
    cmd = [
        'qemu-system-x86_64', '-enable-kvm', '-cpu', 'host',
        '-m', '1024', '-smp', '1', '-display', 'none', '-no-reboot', '-monitor', 'none',
        '-kernel', VMLINUZ, '-initrd', INITRD,
        '-append', 'console=ttyS0,115200 rdinit=/bench-init benchfs=' + guestfs,
        '-drive', 'file=%s,format=raw,if=virtio,readonly=on,cache=none' % image,
        '-serial', 'file:' + log,
    ]
    t0 = time.perf_counter()
    timed_out = False
    try:
        p = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
                           timeout=timeout)
        rc = p.returncode
        stderr = p.stderr.decode(errors='replace')
    except subprocess.TimeoutExpired:
        timed_out = True
        rc = -1
        stderr = 'timeout'
    dur = time.perf_counter() - t0
    res = parse_guest_log(log) if os.path.exists(log) else {}
    sha_file = os.path.join(LOGS_FIRST, 'source-manifest.sha256')
    source_sha = open(sha_file).read().split()[0] if os.path.exists(sha_file) else None
    res.update({
        'name': name, 'image': image, 'qemu_rc': rc,
        'guest_wall_seconds': round(dur, 3), 'timed_out': timed_out,
        'stderr': stderr[:500],
        'source_manifest_sha256': source_sha,
        'manifest_matches_source': res.get('manifest_sha256') == source_sha,
    })
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--level', type=int, required=True)
    ap.add_argument('--image', required=True)
    ap.add_argument('--boot-runs', type=int, default=2)
    args = ap.parse_args()
    os.makedirs(OUT, exist_ok=True)
    os.makedirs(BOOTDIR, exist_ok=True)
    subprocess.run(['chattr', '+C', BOOTDIR], stderr=subprocess.DEVNULL)
    name = 'zstd%d' % args.level
    iso = make_iso(name, args.image)
    boots = []
    for i in range(args.boot_runs):
        run_name = name if i == 0 else '%s-run%d' % (name, i + 1)
        boots.append(boot_once(run_name, iso))
    guest = guest_random_read(name, args.image)
    out = {
        'level': args.level,
        'image': args.image,
        'image_bytes': os.path.getsize(args.image),
        'iso': iso,
        'iso_bytes': os.path.getsize(iso),
        'boots': boots,
        'guest_random_read': guest,
    }
    with open(os.path.join(OUT, 'measure-%s.json' % name), 'w') as f:
        json.dump(out, f, indent=2)
    print(json.dumps(out, indent=2))


if __name__ == '__main__':
    main()
