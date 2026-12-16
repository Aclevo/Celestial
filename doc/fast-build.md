# The fast build path

`scripts/build-iso-fast.sh` packs the image once and then rebuilds only what
changed. The release and test images now use SquashFS zstd level 3 at a 1 MiB
block. The benchmark on the release tree measured 34.6 s to pack with this
setting against 1,199.5 s with the old xz setting, so the base pack and a full
repack are no longer the dominant cost.

## Why the pack was the cost

The full build (`scripts/build-iso-rootless.sh`) unpacks the reference image,
applies the tree, and then repacks about 4.3 GB with `zstd -b 1M
-Xcompression-level 3` from `auto/config`. The ISO format benchmark measured
this setting at 1,748,881,408 bytes and 34.6 s on the 4-core machine, against
1,440,452,608 bytes and 1,199.5 s with `xz -b 1M -Xbcj x86`. The tree work
around the pack is still the larger part of a full build.

The fast path separates the two:

    base    one tree and one packed image, built once, kept between builds
    layer   the files that differ from the base, packed with zstd level 3
    test    an ISO that boots both, base under the layer
    release one tree, packed with zstd level 3 exactly as before

## What it looks like

    .fast-build/base                  the tree, files read-only
    .fast-build/base.modes            mode and path of every file in it
    .fast-build/base.paths            every path in it
    .fast-build/base.squashfs         packed once, zstd level 3, the release settings
    .fast-build/base.binary           the ISO tree: boot files, pool, boot menus
    .fast-build/base.initrd-test.img  an initrd that stacks two images
    .fast-build/layer                 the changed files of the current change
    .fast-build/layer.squashfs        those files, zstd level 3
    .fast-build/test.binary           the test ISO tree for one build

    scripts/build-iso-fast.sh --make-base     build the base (362 s)
    scripts/build-iso-fast.sh --test          a test ISO after an edit (33 s)
    scripts/build-iso-fast.sh --release       the release ISO (65 s, no change)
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
- The test ISO's initrd is 109 MB against the stock 91 MB, so it is about
  18.9 MB larger than the release ISO. Its `unpackfs.conf` also differs, as above.

## Measurements

Machine: 4 cores, 3.8 GB RAM, btrfs on `/home`. The rootless rebuild and the fast
base pack ran while another benchmark job (a zstd level sweep on the same
machine) was using the 4 cores, so their measured pack times are higher than the
isolated 34.6 s benchmark. Sizes are exact.

| | This rebuild with zstd:3 |
|---|---|
| Rootless release build, total | 415 s (pack 94 s) |
| Rootless test build, total | 305 s (pack 87 s) |
| Fast base build, once | 362 s (tree 174 s, test initrd 49 s, pack 88 s, binary tree 35 s) |
| Fast test build after one file change | 33 s (layer 11 s, ISO 21 s) |
| Fast release build, no change | 65 s (ISO 22 s, six gates) |
| Release ISO | 2,201,616,384 bytes |
| Test ISO, rootless build (zstd:3) | 2,201,616,384 bytes |
| Test ISO, fast build with one change | 2,220,474,368 bytes |
| Base squashfs | 1,785,978,880 bytes |
| Rootless release squashfs | 1,785,831,424 bytes |
| Rootless test squashfs | 1,785,843,712 bytes |
| Layer squashfs, one file | 4,096 bytes |

The rootless test ISO has the same size as the release ISO because both now use
the same zstd level 3 setting. The fast test ISO is larger by the patched test
initrd (109,459,107 bytes against the stock initrd).

## Tests run on the images from this path

**Six gates on the release image** (unpacked from the release ISO into
`/var/tmp/celestial-zstd-gates`): all exit 0.

    check-special-modes     OK   26 required paths, 19 setuid/setgid
    check-package-manifest  OK   2016 packages
    check-image-hygiene     OK   2016 packages, no build tooling, clean /tmp
    check-desktop-entries   OK   168 application entries
    check-fast-startup      OK
    check-recovery-mode     OK

The fast release build ran the same six gates against its own image and all
passed (log `build-zstd-fast-release.log`).

**Live boot check** (release ISO kernel/initrd, console `ttyS0`, logged in as
`user`/`live`):

- normal Live entry: `PLASMASHELL=1`, `SDDM=active`, a user session on seat0;
- Celestial Recovery entry (`celestial.recovery=1`): `SDDM=inactive`,
  `RECOVERY=active`, `PLASMASHELL=0`.

**Calamares install and check** on the release ISO, work directory
`/var/tmp/celestial-zstd-calamares` (not `/tmp`):

- install (`-m 1536`, 988 s): `PASS  Calamares started`,
  `PASS  the install finished`, Calamares wrote `completion: succeeded`,
  `calamares-smoke: OK (all checks passed)`.
- check (`-m 2048`, 164 s): 12 PASS, `FAILURES=0`, snapshot number 5,
  `calamares-smoke: OK (all checks passed)`.

### Give the install room and time

`/tmp` on this host is a 1.9 GB tmpfs. The installed disk needs 3.1 GB, so a run
with `-o /tmp/...` fills the RAM, the disk image stops growing, and QEMU cannot
even write a screenshot: `No space left on device`. Put the work directory on a
real filesystem (`-o /var/tmp/celestial-zstd-calamares` here).

The wait in `smoke-calamares-btrfs.sh` is 1200 polls of 3 s, which covers 60
minutes for a loaded machine, and the step timeout is 4000 s so the serial step
does not end before the last poll. The install also needs 2 cores and 1536 MB;
it ran fine at that size.
