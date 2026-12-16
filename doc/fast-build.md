# The fast build path

`scripts/build-iso-fast.sh` packs the image once and then rebuilds only what
changed. A test build after a one file change takes 26 s instead of the 1,226 s
pack of the full build, and a release with no changes reuses the base image and
takes 64 s.

## Why the pack is the cost

The full build (`scripts/build-iso-rootless.sh`) unpacks the reference image,
applies the tree, and then repacks 4.3 GB with `xz -b 1M -Xbcj x86` from
`auto/config`: 1,226 s of the last build, on 4 cores. The tree work around it
takes about 250 s. Every edit pays both.

The fast path separates the two:

    base    one tree and one packed image, built once, kept between builds
    layer   the files that differ from the base, packed with zstd in seconds
    test    an ISO that boots both, base under the layer
    release one tree, packed with xz exactly as before

## What it looks like

    .fast-build/base                  the tree, files read-only
    .fast-build/base.modes            mode and path of every file in it
    .fast-build/base.paths            every path in it
    .fast-build/base.squashfs         packed once, xz, the release settings
    .fast-build/base.binary           the ISO tree: boot files, pool, boot menus
    .fast-build/base.initrd-test.img  an initrd that stacks two images
    .fast-build/layer                 the changed files of the current change
    .fast-build/layer.squashfs        those files, zstd
    .fast-build/test.binary           the test ISO tree for one build

    scripts/build-iso-fast.sh --make-base     build the base (once, 1,417 s)
    scripts/build-iso-fast.sh --test          a test ISO after an edit (26 s)
    scripts/build-iso-fast.sh --release       the release ISO (64 s, no change)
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
- The test ISO's initrd is 109 MB against the stock 91 MB, so it is 18.6 MB
  larger than the release ISO. Its `unpackfs.conf` also differs, as above.

## Measurements

Machine: 4 cores, 3.8 GB RAM, btrfs with `compress=zstd:3` on `/home`.

| | Today's full build | Fast path |
|---|---|---|
| Base build, once | - | 1,417 s (pack 1,235 s) |
| Test build after one file change | about 1,480 s (pack 1,226 s + tree) | 26 s |
| Release build, no change | about 1,480 s | 64 s |
| Release pack when something changed | 1,226 s | 1,235 s (same pack) |
| Release ISO | 1,890,271,232 bytes | 1,890,271,232 bytes |
| Test ISO | - | 1,908,867,072 bytes |
| Base squashfs | 1,474,179,072 bytes | 1,474,252,800 bytes |
| Layer squashfs, one file | - | 4,096 bytes |

The ~1,480 s of today's build is the measured 1,226 s pack plus the roughly
250 s of tree work that the same script does around it. The release pack of the fast path is
the base pack, measured at 1,235 s with the same options, so a release that
carries a change pays it again; a release with no change pays nothing.

Boot to the desktop, from `/proc/uptime` when `plasmashell` was first seen:

| Image | Images on the medium | Uptime at the desktop |
|---|---|---|
| Test ISO | 2 (base + layer) | 61.5 s |
| Release ISO | 1 | 113.0 s |

The two runs did not meet the same machine: the test ISO booted on an idle
machine and the release ISO booted while another build and another virtual
machine were running on the same 4 cores. Read the pair as "the extra layer
costs nothing that shows above this noise", not as a speedup.

## Tests run on the images from this path

Five gates on the release image: 26 special-mode paths, 2015 packages, clean
hygiene, 168 desktop entries, `check-fast-startup: OK`.

21 live-session checks on the test ISO and on the release ISO: all pass. The
changed file in the test ISO: `sha256sum` inside the running system equals the
file on the host.

### Calamares on the release ISO

`scripts/smoke-calamares-btrfs.sh --stage install`, then `check`, `snapshot`
and `rollback`, all on the same disk, work directory `/var/tmp/fast-calamares`.
The install ran with 1536 MB and 2 cores; the other stages with 2048 MB.

install

    PASS  Calamares started
    PASS  the install finished
    completion: succeeded
    calamares-smoke: OK (all checks passed)

check

    PASS  installed: the desktop is running
    PASS  installed: root has zstd:3, noatime, subvol=@
    PASS  installed: all nine subvolumes
    PASS  installed: every btrfs mount has the options
    PASS  installed: fstab lines have the options
    PASS  installed: install snapshot listed
    PASS  installed: snapper lists the install snapshot
    PASS  installed: snapshot submenu in GRUB
    PASS  installed: offline apt made a pre/post pair
    PASS  installed: test snapshot created
    PASS  installed: verifier found no fault
    PASS  snapshot number: 5
    calamares-smoke: OK (all checks passed)

snapshot

    PASS  snapshot: root is the snapshot subvolume
    PASS  snapshot: root is read-only
    PASS  snapshot: later file is gone
    PASS  snapshot: home files stay out of the root snapshot
    PASS  snapshot: verifier found no fault
    PASS  rollback: new @ created
    calamares-smoke: OK (all checks passed)

rollback

    PASS  rollback: root is @ again
    PASS  rollback: later file is gone
    PASS  rollback: a root rollback keeps home files
    PASS  rollback: old root kept
    PASS  rollback: snapper still works
    PASS  rollback: verifier found no fault
    calamares-smoke: OK (all checks passed)

### The images this run left

| Image | Bytes | sha256 |
|---|---|---|
| `celestial-5.0.0-rootless-amd64.iso` (release) | 1,890,271,232 | `297a12be3755a6f44b4c6dfa63bb012a1ab7106b2a37cd4cb86ab42bac93f1fd` |
| `celestial-5.0.0-rootless-amd64-test.iso` (test) | 1,908,867,072 | `6bb24c967d9bff769f49fc9479522eab69adebb17b38d3ee60bf3b72e956aab2` |
| Reference release ISO, for the size comparison | 1,890,271,232 | `5ecaa03d00725f0e7ded9b10a69c8b7a36a72018fc99f6e73879b82a7753886d` |

### Give the install room and time

`/tmp` on this host is a 1.9 GB tmpfs. The installed disk needs 3.1 GB, so a run
with `-o /tmp/...` fills the RAM, the disk image stops growing, and QEMU cannot
even write a screenshot: `No space left on device`. Put the work directory on a
real filesystem (`-o /var/tmp/fast-calamares` here).

That is what ended the two earlier runs: `/tmp` filled at about 1 GB of disk
image, the install stalled, and the wait for `completion:` ran out. It was not
the machine load and not the image.

On a quiet machine the install itself took 7 minutes (confirm dialog 19:30,
finished page 19:37). The wait in `smoke-calamares-btrfs.sh` is 1200 polls of
3 s, which covers 60 minutes for a loaded machine, and the step timeout is
4000 s so the serial step does not end before the last poll. The install also
needs 2 cores and 1536 MB; it ran fine at that size.
