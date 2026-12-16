# Live rootfs image format benchmark: SquashFS, EROFS and Btrfs

Benchmark of four read-only image formats made from the Celestial 5.0.0 live
rootfs, all built from the same source tree and measured with **no admin
access** (every command ran as the normal user `ob`; no `sudo`, `pkexec` or
elevation request).

Measured 14–15 December 2026 in the `Celestial-bench` worktree on branch
`bench-iso-formats`.

## Headline results

| Image | Size (bytes) | Size (MiB) | Pack wall (s) | Avg busy cores | Seq read (s) | Seq read (MB/s) | 1000 random files (s) | Avg ms/file | Boot to desktop (s) | Mounted memory (Slab / MemAvailable drop) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| squashfs-zstd3 | 1,748,881,408 | 1,667.9 | 34.62 | 3.83 | 3.724 | 469.6 | 10.519 | 10.52 | 36.6 | 4.11 MiB / 4.12 MiB |
| squashfs-xz | 1,440,452,608 | 1,373.7 | 1,199.50 | 4.00 | 3.108 | 463.4 | 30.671 | 30.67 | 66.1 | 4.10 MiB / 4.12 MiB |
| erofs-zstd3 | 2,095,349,760 | 1,998.3 | 143.72 | 3.84 | 4.522 | 463.4 | 0.451 | 0.45 | not bootable¹ | 0.51 MiB / 0.50 MiB |
| btrfs-zstd3 | 3,402,629,120 | 3,245.0 | 69.01 | 0.98 | 7.313 | 465.3 | 1.585 | 1.59 | 34.2² | 0.67 MiB / 0.03 MiB |

¹ Stock live-boot cannot mount EROFS: the release initrd has no `erofs` module
and does not scan `.erofs` files. See [Boot tests](#boot-tests).

² Btrfs boot time is with the image renamed to `live/filesystem.squashfs` so
that stock live-boot finds it; a natural `filesystem.btrfs` name is not scanned
by stock live-boot. See [Boot tests](#boot-tests).

Key points:

- SquashFS zstd:3 packs in 34.6 s, 35× faster than the release xz settings
  (1,199.5 s), costs 21.4 % more space (294 MiB), reads random small files 2.9×
  faster and boots 29.5 s sooner.
- EROFS zstd:3 has the fastest random small-file read (0.45 s vs 10.5 s for
  SquashFS zstd:3 and 30.7 s for SquashFS xz), uses the least mounted kernel
  memory, but is 45.5 % larger than SquashFS xz and cannot boot with the stock
  release initrd.
- Btrfs with zstd:3 is 2.36× the SquashFS xz size and uses mostly one core
  while packing. It boots slightly faster than SquashFS zstd:3 when renamed,
  and random reads are much faster than SquashFS but slower than EROFS.
- Sequential raw-image reads are all limited by the SATA SSD at about
  463–470 MB/s.

## Machine and benchmark conditions

- **CPU:** Intel Core i5-2520M @ 2.50 GHz, 1 socket, 2 physical cores,
  2 threads per core, 4 logical CPUs.
- **RAM:** 3.7 GiB total on the host.
- **Host kernel:** 7.3.5-2-cachyos (x86_64).
- **Storage:** Samsung SSD 870 EVO 1 TB (`/dev/sda3`, SATA). The host root and
  `/var/tmp` are on the same btrfs filesystem, mounted with
  `compress=zstd:3,ssd,discard=async,space_cache=v2`.
- **`/tmp`:** 1.9 GiB tmpfs (RAM disk). It was used only for temporary Unix
  sockets and small logs, never for images or source trees.
- **`/var/tmp`:** real SSD (287 GiB free at the end), not a RAM disk.
- **Image location:** all source trees, format images, test ISOs and boot ISOs
  were under `/var/tmp/celestial-bench` on the real SSD. Image directories were
  marked `chattr +C` (NOCOW) so host btrfs compression or COW did not affect the
  packed images or sequential read results.
- **Tools (all run as the normal user):** `mksquashfs` 4.7.5, `mkfs.erofs`
  (erofs-utils) 1.9.4, `mkfs.btrfs` (btrfs-progs) 7.3, `xorriso` 1.5.8,
  `qemu-system-x86_64` 11.1.3. Packing ran inside rootless `podman unshare`
  user namespaces so the packers could record the exact numeric owners/modes
  without root.
- **Packs:** run one at a time, sequentially, with no other benchmark job
  running.
- **No admin:** cache dropping on the host (`/proc/sys/vm/drop_caches`) is not
  available to a normal user, so host sequential reads use `O_DIRECT`.
  Mounting images, dropping guest caches, random reads, memory and manifest
  verification were done inside KVM guests.

## Source tree and consistency checks

Source: the release ISO
`/home/ob/Projects/Celestial/iso/celestial-5.0.0-rootless-amd64.iso`, whose
`live/filesystem.squashfs` is 1,440,452,608 bytes.

- Unpacked with `unsquashfs` as user, then copied with `cp -a` to
  `/var/tmp/celestial-bench/stage/rootfs`.
- `unsquashfs` drops setuid/setgid bits. Inside a rootless user namespace,
  ownership and modes were restored from `config/special-modes.list` (resolved
  through the rootfs `/etc/passwd` and `/etc/group`) and the setuid/setgid bits
  were restored. This includes non-root owners such as `usr/bin/at` (1:1,
  6755), `etc/shadow` (0:42, 0640), `var/cache/man` (6:12, 0755),
  `var/spool/cron/crontabs` (0:997, 1730), `usr/bin/plocate` (0:106, 2755) and
  `usr/lib/dbus-1.0/dbus-daemon-launch-helper` (0:991, 4754). Exact numeric
  owners were preserved instead of using an `--all-root` option.
- A deterministic manifest was generated for the source tree and for each
  mounted image inside the guest: path, type, mode including special bits,
  numeric uid:gid, and size/nlink for regular files or target for symlinks.
  - Source manifest: 141,055 entries — 8,926 directories, 92,549 regular files,
    39,580 symlinks; SHA-256
    `90ddb7e24cb3844b759aebd88e66cb7168480d450a78b2ba512ab8a25b388f99`.
  - All four mounted images produced the **same** manifest SHA-256, the same
    line count (141,055) and the same type counts. Ownership, modes, special
    bits, hard-link counts (`nlink`), file sizes and symlink targets therefore
    match the source tree for all formats.

## Format construction (rootless)

All four images were packed from the same tree
`/var/tmp/celestial-bench/stage/rootfs` (the Btrfs source root is
`/var/tmp/celestial-bench/stage`, which contains that tree). The packers ran
inside `podman unshare`, so no host root was used.

### SquashFS zstd:3

```
podman unshare mksquashfs stage/rootfs images/filesystem.squashfs.zstd3 \
  -comp zstd -Xcompression-level 3 -b 1M -processors 4 \
  -no-duplicates -wildcards -ef config/rootfs/excludes -noappend -no-progress
```

### SquashFS xz (current release settings)

```
podman unshare mksquashfs stage/rootfs images/filesystem.squashfs.xz \
  -comp xz -b 1M -Xbcj x86 -processors 4 \
  -no-duplicates -wildcards -ef config/rootfs/excludes -noappend -no-progress
```

The repacked image size is 1,440,452,608 bytes, identical to the release
`filesystem.squashfs` size.

### EROFS zstd:3

```
podman unshare mkfs.erofs -z zstd,level=3 --workers=4 --preserve-mtime \
  -L Celestial-5.0.0 images/filesystem.erofs stage/rootfs
```

Uses `mkfs.erofs` defaults: 4 KiB blocks, default cluster and metadata settings.
The tool reports 511,560 4-KiB blocks, 136,674 inodes, 26,573 metadata blocks
and 0 deduplicated bytes.

### Btrfs zstd:3

```
truncate -s 12G images/filesystem.btrfs
podman unshare mkfs.btrfs -f -r stage --subvol default:rootfs \
  --compress zstd:3 --shrink -L Celestial-5.0.0 images/filesystem.btrfs
```

- **Filled without mounting:** yes. The image file was created and filled
  directly by `mkfs.btrfs --rootdir`; no mount was used to fill it.
- **Compression applied:** yes. `--compress zstd:3` was passed and the
  `mkfs.btrfs` log reports `Compress: zstd:3`. The image looks up the source
  tree in a default subvolume named `rootfs`.
- Resulting filesystem from the log: 3.17 GiB device size, data single
  2.64 GiB, metadata DUP 256.00 MiB, system DUP 8.00 MiB, 16 KiB nodes,
  4 KiB sectors, `extref`, `skinny-metadata`, `no-holes`, `free-space-tree`,
  `block-group-tree`, CRC32C checksums, 1 device.
- The image file is sparse on the host (logical 3,402,629,120 bytes, about
  2.2 GiB allocated). A minimal ISO made from it is fully 3,403,003,904 bytes.
  For the sequential raw read, a dense (`cp --sparse=never`) copy in the same
  NOCOW directory was used, because reading sparse holes would not represent
  reading the bytes from an ISO or block device.
- Mounted read-only as `-t btrfs -o ro,noatime,subvol=rootfs` inside the guest;
  no host mount was performed.

## Measurements

### Pack time and size

Packs ran sequentially. Wall time is from `timed_run.py`; "avg busy cores" is
total system non-idle CPU time from `/proc/stat` divided by wall time; child CPU
is the packer process tree's user+system CPU time via `rusage`. Raw data is in
`bench/logs/timings.jsonl` and packer logs in `bench/logs/pack-*.log`.

| Format | Size (bytes) | Pack wall (s) | Avg busy cores | Child CPU (s) |
|---|---:|---:|---:|---:|
| squashfs-zstd3 | 1,748,881,408 | 34.618 | 3.834 | 110.535 |
| squashfs-xz | 1,440,452,608 | 1,199.505 | 3.995 | 4,587.804 |
| erofs-zstd3 | 2,095,349,760 | 143.719 | 3.837 | 513.891 |
| btrfs-zstd3 | 3,402,629,120 | 69.006 | 0.983 | 50.893 |

Sizes are raw image bytes (1 MiB = 1,048,576 bytes). Minimal boot ISOs add
about 0.36 MiB of ISO metadata over the image; their sizes are 1,749,256,192
bytes (squashfs-zstd3), 2,095,724,544 bytes (erofs) and 3,403,003,904 bytes
(btrfs). The release ISO itself is 2,011,299,840 bytes including its own
boot files.

### Sequential read (whole image)

Method: host user-space read of the entire image with 1 MiB buffers and
`O_DIRECT` (`bench/seq-read`, verified `SEQ_DIRECT=1`), after `sync`. The host
user cannot drop caches without admin, so `O_DIRECT` bypasses the host page
cache; all images were on the Samsung SSD on a NOCOW directory. Btrfs was read
from a dense copy as noted above. MB/s is 10^6 bytes/s.

| Format | Read seconds | MB/s | Bytes read |
|---|---:|---:|---:|
| squashfs-zstd3 | 3.724343 | 469.581 | 1,748,881,408 |
| squashfs-xz | 3.108243 | 463.430 | 1,440,452,608 |
| erofs-zstd3 | 4.521815 | 463.387 | 2,095,349,760 |
| btrfs-zstd3 | 7.312945 | 465.288 | 3,402,629,120 |

All four are effectively equal (~463–470 MB/s), consistent with the SATA SSD
sequential read limit. Larger images naturally take longer to read in full.

### Random read of 1000 small files

Method: 1000 deterministic randomly selected regular files of 1–65,536 bytes
(seed 20261215; 5,534,785 bytes in total), read in sampled order inside a KVM
guest using the Celestial 6.12.118 kernel and the release initrd plus a small
test initramfs. Guest cache was dropped before the run (`echo 3 >
/proc/sys/vm/drop_caches`). The image was attached read-only as a virtio disk
with `cache=none`, so reads reached the real host disk. Guest: 1 GiB RAM,
1 vCPU. `bench-reader` opens and reads each file fully; reported seconds are
wall time for all 1000 files, average is `seconds * 1000 / 1000`.

| Format | Total seconds | Avg ms/file | Files | Bytes | Errors |
|---|---:|---:|---:|---:|---:|
| squashfs-zstd3 | 10.519421 | 10.52 | 1000 | 5,534,785 | 0 |
| squashfs-xz | 30.671063 | 30.67 | 1000 | 5,534,785 | 0 |
| erofs-zstd3 | 0.451069 | 0.45 | 1000 | 5,534,785 | 0 |
| btrfs-zstd3 | 1.585338 | 1.59 | 1000 | 5,534,785 | 0 |

The large SquashFS difference is consistent with its 1 MiB compression blocks
(reading one small file can require decompressing a whole 1 MiB block), whereas
EROFS defaults to 4 KiB blocks and Btrfs uses smaller compressed extents.

### Boot tests

Method: `bench/boot-time.py` boots an ISO in QEMU/KVM (2 GiB RAM, 2 vCPU,
`-cpu host`, `-enable-kvm`, CD-ROM `cache=none`, serial console). The test ISOs
were made with `xorriso` from the release `iso/live/vmlinuz` and
`iso/live/initrd.img` plus a single live image under `/live/`:

- release xz: the shipped release ISO copied unchanged to the test directory.
- squashfs zstd:3: minimal ISO with the zstd:3 image as
  `/live/filesystem.squashfs`.
- erofs and btrfs: tested both with their natural name
  (`filesystem.erofs`, `filesystem.btrfs`) and renamed to
  `filesystem.squashfs` so stock live-boot's extension scan finds it.

After serial login as `user`/`live`, the script reads the `plasmashell` process
start time from `/proc/<pid>/stat` (`starttime` ticks) and converts it to
seconds from QEMU launch using the guest `/proc/uptime` and host marker time.
This removes serial-login delay from the desktop-ready time. Each boot was run
twice.

| ISO / image name | Boot to Plasma (s), run 1 / run 2 | Result |
|---|---:|---|
| release ISO (SquashFS xz) | 66.41 / 65.81 | Desktop ready |
| squashfs-zstd3 | 37.16 / 36.00 | Desktop ready |
| btrfs-zstd3, renamed `filesystem.squashfs` | 34.09 / 34.29 | Desktop ready |
| btrfs-zstd3, natural `filesystem.btrfs` | — | Failed to reach login/desktop within 90 s; log stops after ISO mount (stock live-boot does not scan `.btrfs`) |
| erofs-zstd3, natural `filesystem.erofs` | — | Failed to reach login/desktop within 70 s; log stops after ISO mount (stock live-boot does not scan `.erofs`) |
| erofs-zstd3, renamed `filesystem.squashfs` | — | Failed: live-boot finds the file and `blkid` identifies it, then prints `BOOT FAILED! ... Can not mount` because the release initrd has no `erofs` module |

Consequences for bootability:

- **SquashFS** (both xz and zstd:3) boots with stock live-boot; zstd:3 reaches
  the desktop markedly sooner.
- **Btrfs** can boot with the stock kernel/initrd because the release initrd
  includes `btrfs.ko`, but only if live-boot finds the image file. The natural
  `.btrfs` suffix is not in stock live-boot's scan list; renaming the image to
  `filesystem.squashfs` makes live-boot use `blkid` and mount it. A native-name
  release would need a live-boot/initrd change or the renamed file.
- **EROFS** cannot boot on the stock release initrd: there is no `erofs.ko`
  in it, and stock live-boot does not scan `.erofs`. This was not worked around
  because the task requires not changing existing ISO/boot behaviour. EROFS
  measurements above use a guest test initramfs that loads an `erofs.ko` and
  mounts the image directly.

### Mounted filesystem memory

Method: in the same 1 GiB / 1 vCPU test guest, `/proc/meminfo` was recorded
after dropping caches, then the image was mounted read-only and the root
directory listed, then `/proc/meminfo` was recorded again. This is mount-time
kernel/filesystem memory, before reading the 1000 test files. "Slab delta" is
kernel slab memory used; "MemAvailable drop" is the change in available memory.
Raw meminfo is in `bench/logs/guest-*.log` and parsed deltas in
`bench/logs/measure-*.json`.

| Format | Slab delta | MemAvailable drop | Other notable deltas |
|---|---:|---:|---|
| squashfs-zstd3 | 4.11 MiB (4,308,992 B) | 4.12 MiB | none |
| squashfs-xz | 4.10 MiB (4,300,800 B) | 4.12 MiB | none |
| erofs-zstd3 | 0.51 MiB (536,576 B) | 0.50 MiB | none |
| btrfs-zstd3 | 0.67 MiB (700,416 B) | 0.03 MiB | Cached +0.45 MiB, KernelStack +0.22 MiB |

For Btrfs the `MemAvailable` drop is small because the new page cache
(~0.45 MiB) offsets the unreclaimable kernel allocations; Slab and the other
listed deltas show the kernel memory actually used. These numbers do not
include page cache from reading files, since the memory check is at mount time.

## What could not be measured

- **Dropping host caches without admin:** not possible as a normal user. Host
  sequential read used `O_DIRECT` instead; guest random reads, memory and
  metadata verification dropped caches inside KVM where the guest is root.
- **Host mounting images:** not possible without root or FUSE (not assumed
  available). All read tests, memory tests and manifest verification were done
  in the KVM guest with a read-only virtio disk.
- **EROFS boot with stock live-boot:** not possible because the release initrd
  has no `erofs` module and stock live-boot does not scan `.erofs`. It was
  skipped rather than rebuilding the release initrd or changing boot scripts.
- **Btrfs boot with its natural filename:** not possible with stock live-boot;
  the reported Btrfs boot time is for the renamed-file workaround.
- **Mounted memory after reading data:** only mount-time footprint was
  measured; post-read page cache would depend on the workload and cache state.

## Raw data and logs

All scripts and raw logs are under `bench/` in the worktree:

- `bench/logs/timings.jsonl` — pack wall/CPU timings.
- `bench/logs/pack-*.log` — packer output (SquashFS, EROFS, Btrfs).
- `bench/logs/measure-all.json`, `measure-*.json` — sequential read, guest
  random read, memory, manifest results.
- `bench/logs/guest-*.log` — guest serial logs (mount lines, meminfo, random
  read, manifest hash/type counts).
- `bench/logs/run-guest.out` — guest run summary.
- `bench/logs/boot-*.json`, `boot-*.log`, `boot-*.out` — boot test results and
  serial logs, including failures for natural EROFS/Btrfs and EROFS renamed.
- `bench/logs/source-manifest.sha256`, `bench/logs/source-manifest.tsv.gz` — source
  manifest and hash.
- `bench/logs/make-boot-isos.out`, `bench/logs/mkiso-*.log` — boot ISO builds.
- `bench/pack-all.sh`, `timed_run.py`, `fix-metadata.sh`, `seq-read.c`,
  `run-guest.py`, `boot-time.py`, `make-boot-isos.sh`, and `bench/guest/` —
  benchmark scripts and guest tools.

No existing build scripts or ISO behaviour were changed; no commits were made.
