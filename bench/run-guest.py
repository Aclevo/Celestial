#!/usr/bin/env python3
"""Run the read tests for all four images inside small KVM guests.

The host is a normal user with no admin access, so SquashFS, EROFS and Btrfs
images are mounted read-only inside a guest that boots the Celestial kernel and
release initrd with a small extra initramfs archive. Each image is attached as
a read-only virtio disk with cache=none, so guest reads reach the real disk.
"""
import json
import os
import re
import subprocess
import sys
import time

BASE = '/var/tmp/celestial-bench'
BENCH = '/home/ob/Projects/Celestial-bench/bench'
LOGS = os.path.join(BENCH, 'logs')
VMLINUZ = os.path.join(BASE, 'iso/live/vmlinuz')
INITRD = os.path.join(BASE, 'bench-initrd.img')
IMG = os.path.join(BASE, 'images')

VARIANTS = [
    ('squashfs-xz', os.path.join(IMG, 'filesystem.squashfs.xz'), 'squashfs'),
    ('squashfs-zstd3', os.path.join(IMG, 'filesystem.squashfs.zstd3'), 'squashfs'),
    ('erofs-zstd3', os.path.join(IMG, 'filesystem.erofs'), 'erofs'),
    ('btrfs-zstd3', os.path.join(IMG, 'filesystem.btrfs'), 'btrfs'),
]

MEM_KEYS = ('MemTotal', 'MemFree', 'MemAvailable', 'Buffers', 'Cached',
            'SReclaimable', 'Slab', 'KernelStack', 'PageTables')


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
    blocks = {}
    for marker in ('MEMINFO_BASELINE', 'MEMINFO_MOUNTED', 'MEMINFO_MOUNTED_DROPPED'):
        m = re.search(r'=== ' + marker + r' ===\r?\n(.*?)(?=\r?\n=== |\r?\nRANDOM_)', txt, re.S)
        if m:
            blocks[marker] = parse_meminfo(m.group(1))
    res['meminfo'] = blocks
    if 'MEMINFO_BASELINE' in blocks and 'MEMINFO_MOUNTED' in blocks:
        b, c = blocks['MEMINFO_BASELINE'], blocks['MEMINFO_MOUNTED']
        res['mem_mount_delta_bytes'] = {k: c.get(k, 0) - b.get(k, 0) for k in MEM_KEYS}
        res['mem_mount_used_mib'] = round((b.get('MemAvailable', 0) - c.get('MemAvailable', 0)) / 1048576.0, 2)
    if 'MEMINFO_BASELINE' in blocks and 'MEMINFO_MOUNTED_DROPPED' in blocks:
        b, d = blocks['MEMINFO_BASELINE'], blocks['MEMINFO_MOUNTED_DROPPED']
        res['mem_dropped_delta_bytes'] = {k: d.get(k, 0) - b.get(k, 0) for k in MEM_KEYS}
        res['mem_dropped_used_mib'] = round((b.get('MemAvailable', 0) - d.get('MemAvailable', 0)) / 1048576.0, 2)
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
    return res


def run_guest(name, img, guestfs, timeout=180):
    log = os.path.join(LOGS, 'guest-%s.log' % name)
    cmd = [
        'qemu-system-x86_64', '-enable-kvm', '-cpu', 'host',
        '-m', '1024', '-smp', '1', '-display', 'none', '-no-reboot', '-monitor', 'none',
        '-kernel', VMLINUZ, '-initrd', INITRD,
        '-append', 'console=ttyS0,115200 rdinit=/bench-init benchfs=' + guestfs,
        '-drive', 'file=%s,format=raw,if=virtio,readonly=on,cache=none' % img,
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
    res.update({'name': name, 'image': img, 'qemu_rc': rc, 'guest_wall_seconds': round(dur, 3),
                'timed_out': timed_out, 'stderr': stderr[:500]})
    return res


def parse_seq(out):
    res = {}
    for key in ('SEQ_DIRECT', 'SEQ_BYTES'):
        m = re.search(key + r'=(\d+)', out)
        if m:
            res[key.lower()] = int(m.group(1))
    for key in ('SEQ_SECONDS', 'SEQ_MBPS'):
        m = re.search(key + r'=([0-9.]+)', out)
        if m:
            res[key.lower()] = float(m.group(1))
    return res


def main():
    os.makedirs(LOGS, exist_ok=True)
    source_sha = None
    sha_file = os.path.join(LOGS, 'source-manifest.sha256')
    if os.path.exists(sha_file):
        source_sha = open(sha_file).read().split()[0]
    results = {'source_manifest_sha256': source_sha, 'variants': {}}
    for name, img, guestfs in VARIANTS:
        print('=== %s ===' % name, flush=True)
        if not os.path.exists(img):
            print('missing image', img)
            continue
        # Host sequential read: O_DIRECT bypasses the host page cache (the host
        # user cannot drop caches without admin). If the image has sparse
        # holes, read a dense copy so the bytes read match an ISO copy.
        subprocess.run(['sync'])
        st = os.stat(img)
        sparse = (getattr(st, 'st_blocks', 0) * 512) < st.st_size
        read_path = img
        dense_copy = None
        if sparse:
            dense_copy = img + '.dense-seq-test'
            subprocess.run(['cp', '--sparse=never', img, dense_copy], check=True)
            read_path = dense_copy
        proc = subprocess.run([os.path.join(BASE, 'seq-read'), read_path],
                              capture_output=True, text=True)
        seq = parse_seq(proc.stdout)
        seq['image_bytes'] = st.st_size
        seq['source_sparse'] = sparse
        seq['read_dense_copy'] = bool(dense_copy)
        seq['stderr'] = proc.stderr[:300]
        if dense_copy and os.path.exists(dense_copy):
            os.unlink(dense_copy)
        guest = run_guest(name, img, guestfs)
        guest['seq'] = seq
        guest['manifest_matches_source'] = (guest.get('manifest_sha256') == source_sha)
        results['variants'][name] = guest
        with open(os.path.join(LOGS, 'measure-%s.json' % name), 'w') as f:
            json.dump(guest, f, indent=2)
        summary = {k: guest.get(k) for k in ('name', 'guest_fs', 'mount_rc', 'random_files',
                                              'random_bytes', 'random_seconds', 'random_avg_ms',
                                              'random_errors', 'mem_mount_used_mib',
                                              'mem_dropped_used_mib', 'manifest_lines',
                                              'manifest_sha256', 'manifest_matches_source',
                                              'type_counts', 'mounted_line', 'bench_end')}
        summary['seq'] = seq
        print(json.dumps(summary, indent=2), flush=True)
    with open(os.path.join(LOGS, 'measure-all.json'), 'w') as f:
        json.dump(results, f, indent=2)


if __name__ == '__main__':
    main()
