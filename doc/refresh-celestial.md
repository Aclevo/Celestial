# Refresh Celestial

**Refresh Celestial** reinstalls a fresh Celestial system from the running
medium and keeps `/home` and user files. It is for a system that needs a clean
root (new packages, kernel, system files) without losing user data.

It is in **Celestial Recovery → Troubleshoot → Refresh Celestial** (key **R**
on the Troubleshoot page). It also has a command-line form:

    sudo celestial-refresh plan [DEVICE]
    sudo celestial-refresh apply [DEVICE] --yes

`plan` reads the disk and prints what will be kept and replaced. It changes
nothing. `apply` repeats the checks and writes only with `--yes`. Both check
first that `unsquashfs` (package `squashfs-tools`) and every layer file are
present and readable, and that the medium carries the recovery kernel and
initrd. A missing tool or file stops the refresh with a plain message before
anything is written.

## Design

Installed Celestial systems use one Btrfs file system with subvolumes at the
top level:

| Subvolume | Mount point | Refresh |
|---|---|---|
| `@` | `/` | replaced with a fresh system |
| `@home` | `/home` | kept; never mounted or written | 
| `@snapshots` | `/.snapshots` | kept; gets the pre-refresh snapshot and the install-end snapshot |
| `@log` | `/var/log` | kept |
| `@cache` | `/var/cache` | kept |
| `@tmp` | `/var/tmp` | kept |
| `@opt` | `/opt` | kept |
| `@srv` | `/srv` | kept |
| `@swap` | `/swap` | kept |
| `@recovery` | `/recovery` | rebuilt read-only from the medium |

Only `@` is replaced. The new root is unpacked from the same stacked SquashFS
layers the installer uses (`live/00-base.squashfs` … `live/60-state.squashfs`,
or `live/filesystem.squashfs` on an older image).

### Safe swap

The old `@` stays in place until the new root is ready:

1. Read the layout and show the plan. Refuse a missing or different layout.
2. Take a read-only snapshot of `@` into `@snapshots/N/snapshot` with a snapper
   `info.xml` (`before refresh OLD to NEW`). If `@snapshots` is missing, create
   it first. If a snapshot cannot be made, stop.
3. Create a staging subvolume `@.refresh-new-<time>` and mount it as the
   target root.
4. Unpack the layers into the staging root. If the layers have no
   `/boot/vmlinuz-*`, copy the kernel from the medium so GRUB can boot the new
   root. Do **not** mount `@home`.
5. Copy the account databases and settings into the new root (see below).
6. Write the standard fstab with the same Btrfs UUID and the old EFI line.
7. In the target chroot: remove the live-only packages (`live-boot`,
   `live-config`, `live-config-systemd`, `live-tools`, `calamares`), run the
   normal `celestial-target-setup.sh` (snapper, GRUB drop-ins, persistent
   journal, `@recovery` from this medium), and build the initramfs with
   `/usr/local/sbin/celestial-initramfs` (dracut for every installed kernel).
8. Unmount everything, then swap names: `@` → `@.before-refresh-<time>` and
   `@.refresh-new-<time>` → `@`. Sync.
9. Mount the new `@` at the target root again, mount the data subvolumes and
   EFI partition, then in the chroot run `grub-install`, `update-grub`, and
   `celestial-install-snapshot.sh` (install-end snapshot, GRUB update, remove
   installer files). This step runs after the swap so GRUB saves `/@` as the
   boot path, not the staging subvolume name. Unmount everything when it is
done.

If any step before step 8 fails, the staging subvolume is deleted and the old
`@` is untouched. If the swap fails, or if a step after the swap fails, the
swap is undone: the new root goes back to its staging name, the old
`@.before-refresh-<time>` goes back to `@`, and the staging subvolume is
deleted. The system stays bootable and the pre-refresh snapshot remains
available.

### What is kept

- **`@home`**, all home folders, files and dotfiles. It is never mounted, so
  Refresh Celestial cannot write to it.
- **User accounts** with UID 1000 to 65533 from `/etc/passwd`, with their
  `/etc/shadow` hashes, `/etc/group` entries (user private groups and groups
  with GID 1000 to 65533) and `/etc/gshadow` entries. New system accounts from
  the fresh ISO stay. UIDs and GIDs do not change, so file ownership stays
  valid.
- **Home folders with no account** (for example an old user whose account was
  deleted). They are kept and listed in the confirmation page.
- **`/etc/sudoers.d`** files, so administrator rules keep working.
- **`/root`** files.
- System settings: `/etc/hostname`, `/etc/hosts`, timezone (`/etc/localtime`,
  `/etc/timezone`), keyboard (`/etc/default/keyboard`) and locale
  (`/etc/default/locale`).
- All data subvolumes listed above, including snapshots, logs and anything in
  `/opt` and `/srv`.
- The EFI system partition and its files; it is reused, not formatted.

### What is replaced

- **`@`**: `/usr`, `/etc` (except the kept files), `/var/lib`, `/boot`,
  kernel, kernel modules, firmware, packages and the boot loader files.
- The installer-only packages are removed, as in a normal install.
- `/etc/machine-id` and `/var/lib/dbus/machine-id` are cleared, so the fresh
  system generates a new identity.
- `@recovery` is rebuilt from the medium.

## UI flow

1. Celestial Recovery → **Troubleshoot** → **Refresh Celestial** (or key **R**).
2. The screen runs `celestial-refresh plan` on the target disk.
   - If the target has no Celestial `@`, no separate `@home` subvolume, a
     non-standard fstab mount or another unsupported layout, a page says
     **Refresh Celestial cannot run** with the reason and **Nothing was
     changed**. There is no yes button.
   - Otherwise the page is titled **Refresh Celestial VERSION?** and lists:
     target device and disk, old and new version, **Kept** (`@home` folders,
     accounts, `/root`, settings, data subvolumes and snapshots, orphan home
     folders), **Replaced** (`@`, `@recovery`, boot loader entries), and the
     snapshot number that will be taken first.
3. **Yes, refresh Celestial** starts `celestial-refresh apply --yes` on the
   progress page. Log lines, including `SNAPSHOT_TAKEN=N`, stay on that page
   and in `/run/celestial-recovery/session.log`.
4. On success the page offers **Reboot now**. On a failure it says **Refresh
   failed**, and **Back to Recovery Options** returns to the main Celestial
   Recovery menu. A cancel (`Ctrl+C` in a terminal, or a signal before the
   swap) prints `REFRESH=cancelled`, deletes the staging subvolume, leaves the
   old root in place, and the screen shows **Refresh cancelled** with **Back
   to Recovery Options**. It does not reboot.
5. If the refresh fails after the snapshot, restore with Celestial Recovery →
   **Troubleshoot** → **Restore to a snapshot** → `#N`, or
   `sudo celestial-snapshot-rollback N`. After a successful refresh the old
   root is kept at `@.before-refresh-<time>`; remove it later with
   `btrfs subvolume delete`.

## Safety rules

- The live medium disk is refused as a target. Exception: recovery booted from
  the installed disk's `@recovery` subvolume; then that disk is the target.
- The target must be a Btrfs file system with a Celestial `@` subvolume and a
  separate `@home` subvolume. Any other layout is refused before writes.
- A mounted target is refused (run from the live or recovery medium).
- A read-only snapshot is taken before any change, when possible.
- `@home` is never mounted during the refresh.
- The old `@` is not renamed or deleted until the new root has passed its
  unpack and chroot setup. If boot loader setup after the swap fails, the
  swap is undone and the old `@` is put back.
- Existing accounts are never deleted or replaced by unknown ones. Home
  folders without accounts are reported, not removed.
- `apply` does nothing without `--yes`.

## Limits

- This is not a package upgrade: user-installed packages in the old root are
  removed; only packages on the medium are installed. User files stay.
- System configuration under `/etc` (except the kept files above), `/usr/local`
  custom files and `/var/lib` data (other than the separate subvolumes) are
  fresh. Keep backups for anything under those paths.
- An encrypted disk, LVM, a separate `/boot` partition or a missing separate
  `@home` subvolume is refused; use Reinstall Celestial instead.
- A kernel change is complete: the kernel and initramfs come from the medium.
  The existing EFI boot entry is replaced with the same `celestial` boot loader
  id; BIOS installs rewrite the disk's boot sector.
- Unknown extra subvolumes at the top level are left untouched and not
  mounted, but are not listed as kept system data.
- Refresh Celestial requires the live medium's layers to be mounted at
  `/run/live/medium/live` or `/run/live/medium/@recovery/live`. On an installed
  recovery boot the kernel and initrd sit beside `@recovery/live`; Refresh
  presents them in the same `live/` layout the target setup expects.

## Tests

Fast tests (no root, no Btrfs, no ISO):

    bash tests/test-refresh.sh

They cover the layout checks (`@`, `@home`, fstab, extra mounts, non-Celestial
root), account merge (passwords, groups, system users, `nobody`), preserved
settings and `/root`, `/etc/sudoers.d` modes, fstab output with the EFI line,
snapshot numbering and `info.xml`, layer ordering, the installed-recovery
medium layout, the preflight check (missing `unsquashfs`, missing or unreadable
layers, missing kernel), source version from a real squashfs, CLI plan refusal
and `apply` without `--yes`.

The recovery gate also compiles the helper and drives the screen without a
display:

    bash scripts/check-recovery-mode.sh

It checks the **Refresh Celestial** tile, the plan text (kept, replaced,
accounts, orphans, snapshot number), the refusal on a bad layout, and that a
cancelled or failed refresh offers **Back to Recovery Options** and returns to
the main menu without a reboot.
