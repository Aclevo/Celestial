# The fast build path

`scripts/build-iso-fast.sh` packs the image once and then rebuilds only what
changed. The release and test images now use SquashFS zstd level 15 at a 1 MiB
block. The zstd-levels benchmark measured this setting at 1,661,779,968 bytes
and 234.5 s to pack, against 1,440,452,608 bytes and 1,199.5 s with `xz -b 1M
-Xbcj x86`. The image is 15.37 % larger than xz. Level 3 is 1,748,881,408
bytes and 34.6 s, 21.41 % larger.

## Why the pack was the cost

The full build (`scripts/build-iso-rootless.sh`) unpacks the reference image,
applies the tree, and then repacks about 4.3 GB with `zstd -b 1M
-Xcompression-level 15` from `auto/config`. The zstd-levels benchmark
(`doc/zstd-levels.md`) measured level 15 at 1,661,779,968 bytes and 234.5 s on
the 4-core machine, against 1,440,452,608 bytes and 1,199.5 s with `xz -b 1M
-Xbcj x86`. The pack is again a large part of a full build.

The fast path separates the two:

    base    one tree and one packed image, built once, kept between builds
    layer   the files that differ from the base, packed with zstd level 15
    test    an ISO that boots both, base under the layer
    release one tree, packed with zstd level 15 exactly as before

## What it looks like

    .fast-build/base                  the tree, files read-only
    .fast-build/base.modes            mode and path of every file in it
    .fast-build/base.paths            every path in it
    .fast-build/base.squashfs         packed once, zstd level 15, the release settings
    .fast-build/base.binary           the ISO tree: boot files, pool, boot menus
    .fast-build/base.initrd-test.img  an initrd that stacks two images
    .fast-build/layer                 the changed files of the current change
    .fast-build/layer.squashfs        those files, zstd level 15
    .fast-build/test.binary           the test ISO tree for one build

    scripts/build-iso-fast.sh --make-base     build the base (320 s)
    scripts/build-iso-fast.sh --test          a test ISO after an edit (23 s)
    scripts/build-iso-fast.sh --release       the release ISO (34 s, no change)
    scripts/build-iso-fast.sh --status        what the work directory holds

A `--change PATH` names one more path to put in the layer. By default the layer
is whatever `config/includes.chroot` holds that differs from the base.

## The base is a directory, not a btrfs image

The plan called for a btrfs image mounted through a loop device. btrfs cannot be
mounted by an unprivileged user: it is not marked `FS_USERNS_MOUNT`, so a loop
mount fails inside rootless podman. The base is a plain directory on the host
filesystem instead, read by path with no mount and no root.

A btrfs subvolume was tried and rejected. An unprivileged user can create one
but cannot delete it: `btrfs subvolume delete` returns EPERM unless the
filesystem was mounted with `user_subvol_rm_allowed`. A rebuild of the base would
leave a tree behind that cannot be removed.

The read-only guard clears the write bit of every file in the base. That changes
the modes a pack would read, so `--make-base` records every mode in
`base.modes` first, and a release merge puts them back before it packs. Without
that file a release would ship mode 444 instead of 644 for every file.

Because the layer is a directory it grows with the filesystem, so the
`btrfs filesystem resize` step of the plan is not needed.

## live-boot unions one image, so the test initrd is patched

live-boot mounts every `live/*.squashfs` of the medium, but then unions only the
first word of its own list:

    rootfs=${rootfslist%% }
    rootfs_dir="${rootfs}${dir}"
    do_union ${unionmountpoint} ${cow_dir} ${rootfs_dir}

`do_union` already accepts a colon separated list of lower layers. The patch is
one block: pass the whole `rootfslist`. With one image the code path is the same
as before, so the patch cannot change a single image build.

The file lives in the initrd, not in the root filesystem, so only the test ISO
carries it. `scripts/patch-live-multi-image.sh` makes the edit, refuses to run if
the anchor moved, rebuilds the initrd with `update-initramfs` in the container,
and checks that the copy inside the initrd carries the change.

The test ISO holds the base as `live/00-base.squashfs` and the layer as
`live/filesystem.squashfs`. The names sort so the layer is the leftmost lower
layer, which overlayfs gives the highest priority.

## The install path on a test ISO

Calamares unpacks one file: `/run/live/medium/live/filesystem.squashfs`. On a
test ISO that file is the layer alone, so the layer carries a two entry
`unpackfs.conf` (base first, then layer). unpackfs unpacks both in order and the
installed system is complete. The release ISO keeps the stock single entry file.

## Limits

- A change can add or edit a file, never delete one. A lower layer of an overlay
  cannot carry a whiteout. A release merge refuses a deletion and asks for a full
  build.
- A fast build does not re-run the hooks and does not change the package set.
  After a change to scripts, lists, hooks or packages, run `--make-base` again.
- The test ISO's initrd is 109,458,596 bytes against the stock 91 MB, so the
  fast test ISO is about 18.9 MB larger than the release ISO. Its
  `unpackfs.conf` also differs, as above.

## Measurements

Machine: 4 cores, 3.8 GB RAM, btrfs on `/home`. No other build or benchmark job
was running during these builds. Sizes are exact.

| | This rebuild with zstd:15 |
|---|---|
| Rootless release build, total | 325 s (pack 174 s) |
| Rootless test build, total | 280 s (pack 170 s) |
| Fast base build, once | 320 s (tree 100 s, test initrd 27 s, pack 171 s, binary tree 17 s) |
| Fast test build after one file change | 23 s (layer 6 s, ISO 17 s) |
| Fast release build, no change | 34 s (ISO 18 s, six gates) |
| Release ISO | 2,113,929,216 bytes |
| Test ISO, rootless build (zstd:15) | 2,113,929,216 bytes |
| Test ISO, fast build with one change | 2,132,803,584 bytes |
| Base squashfs | 1,697,992,704 bytes |
| Rootless release squashfs | 1,697,886,208 bytes |
| Rootless test squashfs | 1,697,894,400 bytes |
| Layer squashfs, one file | 4,096 bytes |
| Test initrd | 109,458,596 bytes |

The fast release build after no change reuses the base image, which was packed
at base time in 171 s. It only packs the ISO (18 s) and runs the six gates. The
rootless test ISO has the same size as the release ISO because both now use the
same zstd level 15 setting. The fast test ISO is larger by the patched test
initrd. The timed fast test ISO was removed, and the clean rootless test ISO was
put back as the final test ISO.

## Tests run on the images from this path

**Six gates on the release image** (unpacked from the release ISO into
`/var/tmp/celestial-zstd15-gates`, log `verify-zstd15-gates.log`): all exit 0.

    check-special-modes     OK   26 required paths, 19 setuid/setgid
    check-package-manifest  OK   2016 packages
    check-image-hygiene     OK   2016 packages, no build tooling, clean /tmp
    check-desktop-entries   OK   168 application entries
    check-fast-startup      OK
    check-recovery-mode     OK

The fast release build ran the same six gates against its own image and all
passed (log `build-zstd15-fast-release.log`).

**Live boot check** (release ISO kernel/initrd, console `ttyS0`, logged in as
`user`/`live`, log `verify-zstd15-live.log`):

- normal Live entry: `PLASMASHELL=1`, `SDDM=active`, a user session on seat0;
- Celestial Recovery entry (`celestial.recovery=1`): `SDDM=inactive`,
  `RECOVERY=active`, `PLASMASHELL=0`.

**Calamares install and check** on the release ISO, work directory
`/var/tmp/celestial-zstd15-calamares` (not `/tmp`):

- install (`-m 1536`, 404 s, log `verify-zstd15-install.log`):
  `PASS  Calamares started`, `PASS  the install finished`, Calamares wrote
  `completion: succeeded`, `calamares-smoke: OK (all checks passed)`.
- check (`-m 2048`, 152 s, log `verify-zstd15-check.log`): 12 PASS,
  `FAILURES=0`, snapshot number 6, `calamares-smoke: OK (all checks passed)`.

### Give the install room and time

`/tmp` on this host is a 1.9 GB tmpfs. The installed disk needs 3.1 GB, so a run
with `-o /tmp/...` fills the RAM, the disk image stops growing, and QEMU cannot
even write a screenshot: `No space left on device`. Put the work directory on a
real filesystem (`-o /var/tmp/celestial-zstd15-calamares` here).

The wait in `smoke-calamares-btrfs.sh` is 1200 polls of 3 s, which covers 60
minutes for a loaded machine, and the step timeout is 4000 s so the serial step
does not end before the last poll. The install also needs 2 cores and 1536 MB;
it ran fine at that size.
