# SquashFS zstd levels compared with the Celestial xz image

Measurement of SquashFS zstd compression levels for the Celestial 5.0.0 live
rootfs, compared with the current release image (SquashFS xz, `-b 1M -Xbcj x86`).

Measured 14 December 2026 in the `Celestial-bench` worktree on branch
`bench-iso-formats`, as the normal user `ob` with no admin access.

## Summary

- The source tree and settings match the earlier format benchmark. SquashFS
  zstd:3 again gave the exact same size: 1,748,881,408 bytes.
- The xz baseline from the earlier benchmark is 1,440,452,608 bytes in
  1,199.505 s (avg 3.995 busy cores).
- zstd levels 3–15 are 15.4–21.4 % larger than xz.
- Levels 19 and 22 fall inside the "within about 10 %" target:
  - zstd:19: 1,557,827,584 bytes, **+8.15 %** over xz, **819.579 s** pack.
  - zstd:22: 1,557,598,208 bytes, **+8.13 %** over xz, **989.820 s** pack.
- **mksquashfs 4.7.5 cannot apply an x86 BCJ filter to zstd.** The option is
  rejected: `mksquashfs: Unrecognised compressor option -Xbcj`. The tool lists
  only `-Xcompression-level` for the zstd compressor. The `-Xbcj` option is
  documented and supported for xz only. No filtered row is possible on this
  machine.
- **Best level: zstd:19.** It is 8.15 % larger than xz and packs in 819.6 s
  (13.7 min). zstd:22 is only 229,376 bytes (0.015 %) smaller, but takes 170.2 s
  (20.8 %) longer. I recommend zstd:19 if the 10 % size target is required.
  If pack time matters more, zstd:15 packs in 234.5 s (3.9 min) at +15.37 %.

## Method and conditions

- Source tree: `/var/tmp/celestial-bench/stage/rootfs`, the same tree used in
  the earlier benchmark (141,055 entries, source manifest SHA-256
  `90ddb7e24cb3844b759aebd88e66cb7168480d450a78b2ba512ab8a25b388f99`).
- Command for each level (same settings as the build and earlier benchmark):

  ```
  podman unshare mksquashfs /var/tmp/celestial-bench/stage/rootfs \
    /var/tmp/celestial-bench/zstd-levels/images/filesystem.squashfs.zstd<N> \
    -comp zstd -Xcompression-level <N> -b 1M -processors 4 \
    -no-duplicates -wildcards -ef config/rootfs/excludes \
    -noappend -no-progress
  ```

- Machine: Intel Core i5-2520M, 2 cores / 4 logical CPUs, 3.7 GiB RAM,
  kernel 7.3.5-2-cachyos. Images were written to a NOCOW directory on the
  Samsung SSD (`/var/tmp`).
- Packs ran one at a time. The other chat ("Switch Celestial ISO to SquashFS
  zstd:3") was building on the same machine at the same time (`apt-get`,
  `store`, `qemu-system-x86`, and other jobs). Host load was sampled every 10 s
  during each pack. Load varies a lot, so wall times are not quiet-machine
  numbers; image sizes are deterministic.
- xz baseline and the earlier zstd:3 timing come from the first benchmark
  (`doc/iso-format-benchmark.md`). That run is the comparison baseline.
- Sizes are raw image bytes. Gap is `image_bytes - 1,440,452,608`.
- Pack wall time and average busy cores come from `bench/timed_run.py`,
  using `/proc/stat` CPU time divided by wall time. "Child CPU" is the
  `mksquashfs` process tree user+system CPU time.
- No build script was changed and no commit was made.

## Pack size, time and cores

| Image | Size (bytes) | Gap to xz (bytes) | Gap to xz (%) | Pack wall (s) | Avg busy cores | Child CPU (s) | Host load1 during pack (min / avg / max) |
|---|---:|---:|---:|---:|---:|---:|---:|
| squashfs-xz (release baseline) | 1,440,452,608 | 0 | 0.00 | 1,199.505 | 3.995 | 4,587.804 | earlier quiet run, not sampled |
| squashfs-zstd:3 | 1,748,881,408 | 308,428,800 | 21.41 | 38.807 | 3.769 | 107.014 | 2.58 / 3.47 / 4.22 |
| squashfs-zstd:6 | 1,684,553,728 | 244,101,120 | 16.95 | 48.520 | 3.887 | 163.201 | 5.11 / 5.92 / 6.68 |
| squashfs-zstd:9 | 1,672,298,496 | 231,845,888 | 16.10 | 63.029 | 3.936 | 221.940 | 6.35 / 6.90 / 7.29 |
| squashfs-zstd:12 | 1,667,305,472 | 226,852,864 | 15.75 | 143.433 | 3.965 | 334.114 | 6.88 / 9.08 / 11.14 |
| squashfs-zstd:15 | 1,661,779,968 | 221,327,360 | 15.37 | 234.489 | 3.981 | 614.633 | 6.37 / 8.42 / 10.37 |
| squashfs-zstd:19 | 1,557,827,584 | 117,374,976 | **8.15** | 819.579 | 3.993 | 2,373.965 | 5.64 / 7.63 / 10.16 |
| squashfs-zstd:22 | 1,557,598,208 | 117,145,600 | **8.13** | 989.820 | 4.253 | 2,790.003 | 4.84 / 7.33 / 9.83 |

Notes:

- zstd:22 shows 4.253 average busy cores because the system-wide counter also
  includes the concurrent build load.
- The earlier benchmark measured zstd:3 at 34.618 s. This rerun measured
  38.807 s while other jobs used the CPU, but the image size is identical.

## Boot time and random-read time for levels within 10 %

Both zstd:19 and zstd:22 are within 10 % of xz, so both got the same boot and
random-read tests as the first benchmark. zstd:3 and xz rows are from the
earlier benchmark for comparison.

| Image | Size (bytes) | Pack wall (s) | Boot to Plasma (s), run 1 / run 2 | 1000 random files (s) | Avg ms/file |
|---|---:|---:|---:|---:|---:|
| squashfs-xz (baseline) | 1,440,452,608 | 1,199.505 | 66.41 / 65.81 | 30.671 | 30.67 |
| squashfs-zstd:3 (earlier) | 1,748,881,408 | 34.618 | 37.16 / 36.00 | 10.519 | 10.52 |
| squashfs-zstd:19 | 1,557,827,584 | 819.579 | 61.95 / 65.84 | 8.652 | 8.65 |
| squashfs-zstd:22 | 1,557,598,208 | 989.820 | 65.61 / 57.13 | 8.525 | 8.52 |

Test details:

- **Boot:** `bench/boot-time.py`, QEMU/KVM, 2 GiB RAM, 2 vCPU, minimal ISO with
  the image as `/live/filesystem.squashfs`, `cache=none` on the CD-ROM,
  serial login, time from QEMU start to `plasmashell` start. Two runs each.
- **Random read:** 1000 deterministic files (seed 20261215, 5,534,785 bytes)
  read in a 1 GiB / 1 vCPU KVM guest with the Celestial kernel, guest cache
  dropped, image attached read-only with `cache=none`. Both runs returned
  0 errors, 1000 files, and a manifest SHA-256 equal to the source tree.
- Boot tests ran while host load was about 4.5–7.7 and another QEMU process
  was active (45–88 % host CPU). Boot times are therefore noisy and affected
  by the concurrent work; do not treat the differences between zstd:19,
  zstd:22 and xz as precise.
- Random-read times are much lower than xz and slightly lower than zstd:3 in
  this test.

## BCJ filter check for zstd

Tested with the installed `mksquashfs` 4.7.5:

```
mksquashfs f.txt test.sq -comp zstd -Xcompression-level 3 -Xbcj x86 ...
mksquashfs: Unrecognised compressor option -Xbcj
mksquashfs: selected compressor "zstd".  Options supported:
    -Xcompression-level <compression-level>
```

So zstd in this mksquashfs supports no BCJ filter. There is no filtered row
to add.

## Raw data and logs

All under `bench/zstd-levels/`:

- `pack-levels.sh`, `measure-level.py` — scripts used for the packs and
  measurements.
- `pack-run.log` — start/end, size, exit code, load and top CPU users for each
  pack.
- `load-pack-squashfs-zstd*.log` — load and top CPU users sampled every 10 s
  during each pack.
- `pack-squashfs-zstd*.log` — mksquashfs output for each level.
- `timings.jsonl` — wall time, CPU time and busy cores for each pack.
- `results.jsonl` — level, image size, exit code and load before/after.
- `measure-run.log` — load and top CPU users around the boot/random tests.
- `measure-zstd19.json`, `measure-zstd22.json` — boot and random-read results.
- `boot-zstd19*.json`, `boot-zstd19*.log`, `boot-zstd22*.json`,
  `boot-zstd22*.log` — boot test results and serial logs.
- `guest-zstd19.log`, `guest-zstd22.log` — guest logs for random read,
  memory and manifest check.
- `mkiso-zstd19.log`, `mkiso-zstd22.log` — boot ISO build logs.
