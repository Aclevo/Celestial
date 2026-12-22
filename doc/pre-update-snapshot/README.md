# Automatic pre-update snapshots

Celestial takes a Btrfs snapshot before package updates change the installed
system. If an update breaks the system, restore the snapshot with **Celestial
Recovery -> Troubleshoot -> Restore to a snapshot**.

The snapshot is a normal snapper snapshot of `/` (`@`) in `/.snapshots`. It is
taken with the installed snapper root configuration and the existing snapshot
layout (`/.snapshots/N/snapshot` plus `info.xml`), so `snapper list`, GRUB's
Celestial snapshots submenu, Celestial Recovery and
`celestial-snapshot-rollback` treat it like every other snapshot.

## Behaviour

- The snapshot is taken before dpkg changes any package. It includes `@` and
  therefore `/etc`, `/var/lib/dpkg`, the kernel in `/boot` and the rest of the
  root file system. `/home` (`@home`) and `/var/log` (`@log`) are separate
  subvolumes and are not part of a root snapshot, like the existing snapshots.
- It runs once before the first package change in an apt transaction. A
  second apt run inside the skip window does not add another automatic
  pre-update snapshot.
- It is skipped when the newest automatic pre-update snapshot is younger than
  `MIN_INTERVAL` seconds (one hour by default). A plain `apt update` does not
  invoke dpkg and takes no snapshot; a no-op `apt upgrade` with nothing to
  change does not invoke dpkg either.
- It fails safe. If the snapshot fails, the helper logs a clear warning in
  `/var/log/celestial/pre-update-snapshot.log` (and on stderr) and exits 0.
  The apt hook also ends in `|| true`, so apt continues the update.
- On a non-Btrfs root, on the live medium, or when snapper is not configured,
  the helper does nothing and exits quietly.
- Every snapshot, skip, warning and retention deletion is logged to
  `/var/log/celestial/pre-update-snapshot.log`. `/var/log` is `@log`, so the log
  survives a rollback.

Celestial turns off the Debian snapper package's own `80snapper` apt pre/post
hook so one apt run takes only the named `pre-update-*` snapshot. The build
config replaces `/etc/apt/apt.conf.d/80snapper` with a no-hook file and sets
`DISABLE_APT_SNAPSHOT="yes"` in `/etc/default/snapper`; the Calamares target
setup keeps that setting for the installed system. snapper itself, its root
config and its snapshot layout stay available for recovery, rollback and
manual snapshots.

## Hook points

`config/includes.chroot/etc/apt/apt.conf.d/80celestial-pre-update-snapshot`:

```
DPkg::Pre-Invoke { "/usr/local/sbin/celestial-pre-update-snapshot || true"; };
```

`DPkg::Pre-Invoke` runs before dpkg changes packages. That covers:

- `apt install`, `apt remove`, `apt upgrade`, `apt full-upgrade`,
  `apt dist-upgrade` and the `apt-get` equivalents;
- `unattended-upgrades`, which installs through apt/dpkg;
- package changes started by `dpkg` through apt.

`APT::Update::Pre-Invoke` is deliberately not used: `apt update` only refreshes
package indexes and changes no installed package.

## Naming

Snapshots are named `pre-update-YYYYMMDD-HHMMSS` in local time, for example
`pre-update-20261216-153000`. The name is the snapper description, so it is the
description shown by `snapper -c root list`, the GRUB snapshot list and
Celestial Recovery.

## Retention

All settings are in one file:
`config/includes.chroot/etc/celestial/pre-update-snapshot.conf` (installed at
`/etc/celestial/pre-update-snapshot.conf`).

| Setting | Default | Meaning |
|---|---|---|
| `SNAPSHOT_PREFIX` | `pre-update` | Description prefix and snapshot name stem |
| `MIN_INTERVAL` | `3600` | Skip another automatic snapshot for this many seconds |
| `KEEP_SNAPSHOTS` | `5` | Keep this many newest automatic pre-update snapshots |
| `SNAPSHOT_DIR` | `/.snapshots` | Snapper snapshot collection |
| `LOG_FILE` | `/var/log/celestial/pre-update-snapshot.log` | Log file |

After a new snapshot, retention deletes only snapshots whose description starts
with `SNAPSHOT_PREFIX-`. Manual snapshots, the install-end `after install`
snapshot, `last_good` snapshots and every other snapshot are never deleted.
When `snapper` cannot create the new snapshot because the disk is full, the
helper deletes its oldest automatic pre-update snapshot and retries, one at a
time, until the new pre-update snapshot fits. This gives an update on a full
disk a rollback point instead of silently continuing without one.
The Debian snapper `NUMBER_LIMIT` cleanup still applies to snapper's own
snapshots.

## Roll back a bad update

0. If the update broke booting, pick **Celestial (last good snapshot)** in the
   GRUB menu first. It boots the newest complete, bootable snapshot (normally
   the `pre-update-YYYYMMDD-HHMMSS` snapshot made before the update) read-only
   without changing `@`. From there, log in and run
   `sudo celestial-snapshot-rollback N`, where `N` is the snapshot number in
   the console notice, or copy files out. See
   `doc/last-good-snapshot/README.md`.
1. Restart into **Celestial Recovery**. Use the installed GRUB entry
   **Celestial Recovery**, or boot the live medium and pick **Celestial
   Recovery**.
2. Open **Troubleshoot -> Restore to a snapshot**.
3. Pick the `pre-update-YYYYMMDD-HHMMSS` snapshot made before the update. The
   list shows the number, date and description.
4. Confirm the restore. Celestial Recovery replaces `@` with the snapshot,
   keeps the old root as `@.rolledback-<time>` and a read-only safety copy as
   `@.before-rollback-<time>`, then restarts.
5. Home files in `@home`, `/var/log` in `@log` and the EFI partition stay as
   they are. Use **Repair the boot loader** if the update also changed the
   boot loader.

The same snapshot can be restored from a read-only snapshot boot with
`sudo celestial-snapshot-rollback N`.

## Limits

- Root snapshot only: files in `@home`, `@log`, `@cache`, `@tmp`, `@opt`,
  `@srv` and `@swap` are not captured. A restore does not bring back deleted
  home files or older logs.
- The EFI system partition is not part of `@`; a bad boot loader update needs
  **Repair the boot loader**.
- Updates that do not use dpkg/apt (for example a Flatpak update) do not
  trigger the hook.
- `dpkg` run directly outside apt does not use apt's `DPkg::Pre-Invoke`. Run
  `sudo celestial-pre-update-snapshot` first for that rare case.
- A snapshot is taken before the package change; it does not protect data
  written after the snapshot outside the root subvolume.
- Snapshots use disk space on the same Btrfs file system until retention or
  snapper cleanup removes them. This helper adds no package and only a few
  kilobytes of scripts/config to the image.

## Files

- `config/includes.chroot/usr/local/sbin/celestial-pre-update-snapshot`
- `config/includes.chroot/etc/celestial/pre-update-snapshot.conf`
- `config/includes.chroot/etc/apt/apt.conf.d/80celestial-pre-update-snapshot`
- `config/includes.chroot/etc/apt/apt.conf.d/80snapper` - disabled Debian hook
- `config/includes.chroot/etc/default/snapper` - `DISABLE_APT_SNAPSHOT="yes"`
- `scripts/check-pre-update-snapshot.sh` - build gate (source tree or sealed
  squashfs)
- `scripts/smoke-pre-update-snapshot.sh` - QEMU test harness
- `doc/pre-update-snapshot/README.md`

## Verification (QEMU, 2026-12-16)

Built the release ISO with `scripts/build-iso-rootless.sh --release` and
installed it with `scripts/smoke-calamares-btrfs.sh --stage install` in QEMU
(work files under `/var/tmp/celestial-presnap-test2`, no network, no sudo on
the host). `scripts/smoke-pre-update-snapshot.sh` then ended
`OK (all checks passed)` with 26 PASS and 0 FAIL:

- First offline apt reinstall took `pre-update-20261216-164118` before dpkg
  changed anything: the snapshot had `/etc`, a kernel, `ro=true`, the marker
  written before apt and not the marker written after apt. `snapper list` and
  `celestial-recovery-target snapshots` both listed the name, marked restorable.
- A second apt run inside `MIN_INTERVAL` succeeded, logged the skip for the
  recent snapshot, and added no second pre-update snapshot.
- With `snapper` replaced by a failing stub and `MIN_INTERVAL=0`, apt still
  succeeded (exit 0), the helper logged
  `WARNING: snapshot failed (snapper rc=1): simulated snapper failure`, and no
  pre-update snapshot was added.
- `celestial-recovery-target rollback /dev/sda1 10` restored the pre-update
  snapshot through the existing Celestial Recovery path. After reboot the root
  was `@`, the post-apt marker was gone, the pre-apt marker was present,
  `@.rolledback-*` and `@.before-rollback-*` were kept and snapper still worked.

The release build ran all ten gates on the sealed `filesystem.squashfs`; every
gate passed, including `check-pre-update-snapshot: OK`. The ISO is
2,113,929,216 bytes, the same byte size as the reference ISO, with the same
2032 packages and no new package. The new image files are 6,761 bytes
uncompressed (helper 5,329, config 885, apt hook 547); the rest is scripts and
documentation outside the image.
