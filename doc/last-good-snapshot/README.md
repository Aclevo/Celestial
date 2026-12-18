# Boot menu entry: Celestial (last good snapshot)

Installed Celestial systems get a top-level GRUB entry **Celestial (last good
snapshot)**. It boots the newest complete, bootable read-only root snapshot
from `/.snapshots` directly, without changing `@`. Use it to escape a bad
update from the GRUB menu, then log in to either roll back or copy files out.

## What the entry boots

`/etc/grub.d/43_celestial_last_good_snapshot` adds this entry with the stable
id `celestial-last-good-snapshot`:

- root: `root=UUID=<btrfs UUID>` with
  `rootflags=subvol=@snapshots/N/snapshot` and `ro`;
- kernel: `/@snapshots/N/snapshot/boot/vmlinuz-V`;
- initrd: `/@snapshots/N/snapshot/boot/initrd.img-V`, with the same `V` as the
  kernel;
- kernel parameters: configured parameters such as `console=` from
  `/etc/default/grub` and `/etc/default/grub.d/*.cfg` are kept, except
  `root=`, `rootflags=`, `resume=`, `resume_offset=`, `crashkernel=`, `oops=`,
  `panic=`, `ro` and `rw`; the entry adds its own read-only snapshot root and
  `quiet splash crashkernel=... oops=panic panic=30`.

Debian's `fstab` may remount `/` with `rw` in the option text; the snapshot
subvolume itself is read-only (`ro=true`), so writes to it are refused, as with
the snapshot entries in **Celestial snapshots (read-only)**.

The snapshot subvolume and its own kernel and initrd all come from the same
snapshot `N`. The entry never writes `@`, never renames a subvolume and never
runs `celestial-snapshot-rollback` for you. After booting it, the boot guard
prints this notice on the console and in the journal:

    Celestial booted the read-only snapshot N. @ was NOT modified.
    To make this snapshot the root, run:
    sudo celestial-snapshot-rollback N

To keep files, copy them to `/home` (`@home`), a USB disk, or another system.
To repair `/etc` or another file on the live root, mount `@` with
`subvol=@` or use Celestial Recovery.

## How the snapshot is picked

`/usr/local/sbin/celestial-last-good-snapshot` picks the snapshot when
`update-grub` runs. `/etc/grub.d/41_celestial_snapshots`' existing watcher
(`celestial-snapshots.path`) reruns `update-grub` when `/.snapshots` changes,
so a new pre-update snapshot updates the entry on the next menu rebuild.
Kernel updates and Celestial Recovery's **Repair the boot loader** also rerun
`update-grub`.

The picker checks snapshots from the highest number down. The first one that
passes all of these wins:

- `/.snapshots/N/info.xml` exists and `/.snapshots/N/snapshot` is a directory;
- the snapshot subvolume is read-only (`btrfs property get ro` is `ro=true`);
- it has `/etc`;
- it has a kernel `boot/vmlinuz-V` with the matching `boot/initrd.img-V`
  (newest matching kernel version in that snapshot);
- `N` is not in `bad_snapshots` of the boot guard state
  (`/var/log/celestial-bootguard/state`).

So the entry normally selects the newest pre-update snapshot made before a
bad update, or the newest known-good snapshot when newer ones are missing or
marked bad. The boot guard's `last_good_snapshot` marker and automatic
fallback use the same matching-kernel-and-initrd rule.

When there is no usable snapshot, the picker exits 1, the generator prints
nothing and exits 0, and the GRUB menu has no **Celestial (last good
snapshot)** entry. `update-grub` still succeeds. When `/` is not Btrfs, the
generator also exits 0 without an entry.

`bad_snapshots` changes at runtime (for example `celestial-bootguard mark-bad
N` or an automated bad-snapshot mark). The GRUB menu is static text until the
next `update-grub`; run `sudo update-grub` to refresh the entry right away.

## Install and update

- **Fresh install:** Calamares runs `update-grub` after the install-end
  snapshot, so the entry is in the first GRUB menu.
- **Existing 5.2.2 system:** the feature is self-contained in Celestial-owned
  files and uses the existing `@` / `@snapshots` layout, with no new
  subvolume, package or `fstab` change:
  - `/usr/local/sbin/celestial-last-good-snapshot`
  - `/etc/grub.d/43_celestial_last_good_snapshot`

  Update from a newer ISO with **Troubleshoot -> Update from ISO** or
  `sudo celestial-iso-update apply --yes` (or apply a component containing
  these files). Both update paths allow these paths. They do not rewrite
  `/boot/grub/grub.cfg`, so run `sudo update-grub` once after the update and
  before the next reboot (or use Celestial Recovery -> **Repair the boot
  loader**). After that, the entry appears in GRUB.

## Files

- `config/includes.chroot/usr/local/sbin/celestial-last-good-snapshot` -
  snapshot picker
- `config/includes.chroot/etc/grub.d/43_celestial_last_good_snapshot` - GRUB
  entry generator
- `config/includes.chroot/usr/local/sbin/celestial-bootguard` - boot guard
  fallback now also requires a matching initrd
- `tests/test-last-good-snapshot.sh` - picker and generator unit test
- `scripts/check-boot-guard.sh` - build gate assertions
- `doc/last-good-snapshot/README.md`

## Tests

```bash
bash tests/test-last-good-snapshot.sh
./scripts/check-boot-guard.sh
```

The unit test uses fake snapshot directories and stub `btrfs`, `findmnt` and
`grub-probe` commands. It checks:

- the newest complete, read-only snapshot with `/etc`, a kernel and its
  matching initrd is picked;
- incomplete snapshots (no matching initrd), writable snapshots and snapshots
  in `bad_snapshots` are skipped;
- the newest kernel with a matching initrd is used inside a snapshot;
- no snapshots, a missing directory and a non-Btrfs root emit no GRUB entry
  and do not fail;
- the generated entry has the title, stable id, read-only `subvol=@snapshots/N/snapshot`,
  and matching kernel and initrd paths for one snapshot `N`, not `@`;
- the ISO update allow list delivers both new files to an installed 5.2.2
  system.

## Limits

- GRUB selects a snapshot at `update-grub` time, not by a live GRUB script.
  New snapshots trigger `celestial-snapshots.path`; a bad-snapshot mark or
  boot-guard state change needs `sudo update-grub` to refresh the menu.
- Only root snapshots (`@` in `/.snapshots`) can be booted this way. `@home`,
  `@log` and the EFI partition stay as they are, like a normal snapshot boot.
- A snapshot without `/etc`, without a read-only subvolume, or without a
  kernel and its matching initrd is skipped.
- The entry boots read-only. Make changes in the live system with
  `celestial-snapshot-rollback N` from the snapshot boot or Celestial Recovery;
  the old root is kept by the rollback script.
## Verification (QEMU, 2026-12-18)

Unit test `bash tests/test-last-good-snapshot.sh` passed, source gate
`./scripts/check-boot-guard.sh` passed, and `check-pre-update-snapshot.sh`,
`check-recovery-mode.sh` and `tests/test-iso-update.sh` still passed.

An installed Celestial Btrfs disk was booted in QEMU (`-enable-kvm`, overlay
`qcow2`) from an existing test install. The two new files were copied into the
installed system (the paths the ISO update delivers), `update-grub` exited 0,
and `/boot/grub/grub.cfg` contained the entry with `--id
celestial-last-good-snapshot`, `rootflags=subvol=@snapshots/18/snapshot`, the
same snapshot's `vmlinuz-6.12.118+deb13-amd64` and its matching
`initrd.img-6.12.118+deb13-amd64`. With `next_entry` set to the entry id, the
next boot landed in snapshot 18: `uname -r` was
`6.12.118+deb13-amd64`, `findmnt` showed
`/@snapshots/18/snapshot`, and the boot guard printed the read-only snapshot
notice with `@ was NOT modified`. The snapshot picker also skipped a snapshot
marked in `bad_snapshots`, an incomplete snapshot and a writable snapshot in
the unit test; the no-snapshot case emitted no GRUB entry.
