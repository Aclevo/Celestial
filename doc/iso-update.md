# Update an installed system from a newer Celestial ISO

Celestial 5.2, 5.2.1, 5.2.2 and 5.3.0 systems can move to 5.3.1 without a fresh Calamares
install. The update takes the Celestial-owned files from the newer ISO and
leaves the disk, `/home`, the kernel, firmware, boot loader and packages in
place.

## Design

The release ISO already splits the image into seven stacked SquashFS layers:

    live/00-base.squashfs       core Debian
    live/10-kernel.squashfs     kernel and modules
    live/20-firmware.squashfs   firmware
    live/30-desktop.squashfs    desktop packages
    live/40-apps.squashfs       application packages
    live/50-celestial.squashfs  Celestial-owned files and overrides
    live/60-state.squashfs      dpkg/apt state and caches

`50-celestial` is the list of paths Celestial owns. It holds every file from
`config/includes.chroot`, the generated identity files (`usr/lib/os-release`,
`etc/os-release`, `etc/issue`), and checked overrides of package paths. The
layer is small (about 700 KiB compressed on 5.2.2).

The update tool is `/usr/local/sbin/celestial-iso-update`. It runs in two
modes:

- **Booted live or Recovery medium (usual path).** It finds the installed
  Btrfs device with `celestial-recovery-target find`, mounts its top level
  (`subvolid=5`) at `/run/celestial-iso-update/top.*`, and works on `@`.
  `@home`, `@log`, `@cache`, `@tmp`, `@opt`, `@srv` and `@swap` are separate
  subvolumes and are never mounted or written.
- **Installed system.** It updates `/` (subvolume `@`) directly and takes the
  snapshot with `snapper -c root create`.

### Finding the ISO

The source does not have to be a plain `.iso` file. A CD/DVD drive (for
example `/dev/sr0` under QEMU/KVM), a USB stick with the ISO written to it, a
mounted ISO directory, and an `.iso` file all work.

The tool looks for a source that carries `live/50-celestial.squashfs`, in this
order:

1. `--source DIR`, `--source FILE.iso`, or `--source /dev/sr0` (a `.iso` file
   or a CD/DVD block device is mounted read-only for the run).
2. `/run/live/medium`, when booted from a Celestial ISO.
3. Mounted `iso9660`/`udf` file systems, and directories under `/media`,
   `/run/media` and `/mnt` (including `.iso` files).
4. A CD/DVD drive (`/dev/sr0` is tried directly), and attached
   `iso9660`/`udf` block devices such as a CD-ROM or a USB ISO.

It reads the ISO version from `usr/lib/os-release` inside `50-celestial`. It
refuses an ISO that is not newer than the installed version, and refuses one
with a different Debian codename unless `--force` is given. This check also
stops the installed `@recovery` medium from updating a system with its own
older layer.

### Change plan

The plan compares every entry in the ISO `50-celestial` layer with the same
path in `@`. It reports:

- `add`: Celestial path absent on the installed system.
- `replace`: content, type or mode differs.
- `delete`: a path recorded in `/var/lib/celestial/iso-update.json` that is
  gone from the new layer. A path is deleted only when it was in the previous
  Celestial state file and is not owned by a dpkg package. The first update
  from 5.2/5.2.1 has no state file, so it deletes nothing.
- `unchanged`: same content, type and mode.

The tool always skips these paths, even when they appear in `50-celestial`:

- `boot`, `usr/lib/modules`, `usr/lib/firmware`, `var/lib/dpkg`,
  `var/lib/apt`, `etc/alternatives`, `var/lib/alternatives`,
  `var/lib/celestial/components`, `var/lib/celestial/snapshots`,
  `var/lib/celestial/iso-update`, `.snapshots`, `home`, `root`.
- Installer-only files that Calamares removes from the installed system
  (`etc/calamares`, `celestial-install` and its desktop and policy files).

Package changes are detected by comparing `live/filesystem.packages` with the
installed `/var/lib/dpkg/status`, and kernel image names in `live/` with
`/boot/vmlinuz-*`. The plan lists changed packages and marks changed
kernel/firmware/boot packages. It does not apply them.

### Snapshot and rollback

The snapshot is made **after the plan and before the first write**:

- Live/Recovery mode: `btrfs subvolume snapshot -r @ @snapshots/N/snapshot`
  plus a normal snapper `info.xml`. The number is the next free number, and
  the description is `before iso update OLD to NEW`. `snapper list`, GRUB's
  snapshot submenu, Celestial Recovery and `celestial-snapshot-rollback` see
  it like any other snapshot.
- Installed mode: `snapper -c root create --description "before iso update
  OLD to NEW" --print-number`.

The tool prints `SNAPSHOT_TAKEN=N`. If a write fails during the same run, it
restores every replaced or deleted path from its backup copy and removes added
files. It also prints the snapshot number and both rollback commands.

The full rollback is the snapshot:

    Celestial Recovery -> Troubleshoot -> Restore to a snapshot -> #N

or, from a read-only snapshot boot:

    sudo celestial-snapshot-rollback N

The restore changes only `@`. Home files in `@home`, logs in `@log` and the
EFI partition stay as they are.

### Kernel, firmware and boot

The update does **not** replace the kernel, initrd, kernel modules, firmware,
GRUB scripts or the boot loader. It never writes `/boot`, so the installed
system stays bootable with its current kernel and GRUB menu. A newer ISO with
a different kernel or firmware is reported as skipped; those changes need
package updates (`apt`) or a fresh install. This is deliberate: copying a new
kernel and modules without updating dpkg, initramfs and GRUB can leave the
system unbootable. Celestial GRUB generator scripts under `/etc/grub.d` are
Celestial-owned and are updated, but the existing `/boot/grub/grub.cfg` is not
regenerated by this tool. Run `sudo update-grub` once after the update and
before the next reboot (or use Celestial Recovery -> **Repair the boot
loader**) so new entries such as **Celestial (last good snapshot)** and the
Celestial GRUB theme appear. That entry and its picker are two Celestial-owned
files, `/etc/grub.d/43_celestial_last_good_snapshot` and
`/usr/local/sbin/celestial-last-good-snapshot`; the theme is delivered as
`/usr/share/grub/themes/celestial/` plus
`/etc/default/grub.d/99-celestial-theme.cfg`. The Celestial boot screen is
delivered as `/usr/share/plymouth/themes/celestial/` plus
`/etc/plymouth/plymouthd.conf` and
`/usr/share/plymouth/plymouthd.defaults` (and
`/etc/default/grub.d/99-celestial-splash.cfg` adds `splash` without `quiet`),
so after the update run both
`sudo update-grub` and `sudo celestial-initramfs` (dracut). They need no new
package, subvolume or `fstab` change. See `doc/last-good-snapshot/README.md`,
`doc/grub-theme/README.md` and `doc/boot-screen/README.md`.

## What the user does

### From the newer ISO or Recovery screen

1. Boot the newer Celestial ISO, or boot the installed system's **Celestial
   Recovery** entry, with the newer ISO attached as a CD/DVD drive (for
   example `/dev/sr0`), a USB stick, an `.iso` file, or a mounted ISO.
2. From the ISO boot menu choose **Update Celestial from this ISO**, or from
   the live desktop open **Update Celestial from ISO**. Both open the update
   screen on the installed disk. From Celestial Recovery, open
   **Troubleshoot** and press **Update from ISO or CD** (key **U**).
3. The screen shows the target disk, old and new version, the source, the
   number of adds/replaces/deletes, and the skipped package/kernel changes.
4. Press **Yes, update to NEW**. The screen shows the plan and command output,
   takes the snapshot, applies the files, and offers **Reboot now**.
5. If it fails, the screen offers to restore the snapshot taken before the
   update. You can also use **Troubleshoot -> Restore to a snapshot** later.

### From the Calamares installer boot entry

Calamares installs a fresh system and erases the chosen disk. The first
Calamares page has an **Update existing system** note that says this in plain
words and points to the update path above. If you started Calamares by mistake,
close it and choose **Update Celestial from this ISO** in the boot menu (or
open Celestial Recovery -> Troubleshoot -> Update from ISO or CD). The same
update screen is also on the live desktop as **Update Celestial from ISO**.

### From a terminal in the live or Recovery session

    sudo celestial-iso-update probe
    sudo celestial-iso-update plan
    sudo celestial-iso-update apply --yes

Useful options:

    --target /dev/sdX    choose the installed Btrfs device when more than one exists
    --source PATH        .iso file, CD/DVD drive (for example /dev/sr0), or ISO mount directory
    --force              allow the same or older ISO version (same-codename rule still applies)

When no source is passed, the tool also probes `/dev/sr0` and other
`iso9660`/`udf` block devices, so a CD/DVD drive works without `--source`.

The menu entries and steps are in the recovery screen under **Troubleshoot**.
The helper is installed on the live ISO and in `@recovery` at
`/usr/local/sbin/celestial-iso-update`.

### From the installed system with an ISO attached

The newer ISO can be a `.iso` file, a mounted ISO directory, or a CD/DVD drive
such as `/dev/sr0`. Run without `--source` to let the tool find it, or name it:

    sudo celestial-iso-update plan --source /path/to/celestial-5.3.1.iso
    sudo celestial-iso-update apply --source /path/to/celestial-5.3.1.iso --yes

    sudo celestial-iso-update plan --source /dev/sr0
    sudo celestial-iso-update apply --source /dev/sr0 --yes

This updates `@` directly. Reboot after it finishes. The same snapshot and
rollback rules apply.

## What changes for 5.2/5.2.1/5.2.2/5.3.0 to 5.3.1

The 5.3.1 ISO changes Celestial-owned files in `50-celestial` (for example
the version in `usr/lib/os-release`, branding values, recovery and updater
scripts, and the pre-update snapshot hook). It keeps the same Debian base
(`trixie`). The update applies those files; `/home`, the installed kernel and
all packages stay as they are.

## Limits

- Only Celestial-owned files in `50-celestial` are updated. New or upgraded
  Debian packages, kernel, firmware and boot loader changes from the ISO are
  reported but not applied.
- A change that needs a new package version or new kernel will run against the
  existing packages and kernel. Use `apt` or a fresh install for those.
- Files deleted by Celestial between releases are removed only after a later
  update has recorded the previous Celestial file list. The first update does
  not delete unrecorded files.
- The root snapshot does not include `@home`, `@log` or the EFI partition.
- User edits to Celestial-owned files (under `/etc`, for example) are replaced
  by the ISO version. The snapshot is the way back.
- Running from the installed system replaces live files; some running
  programs keep the old file until they restart or the system reboots.

## Tests

    bash tests/test-iso-update.sh

The scripted test covers:

- protected-path refuses and version/codename checks;
- snapshot numbering and snapper `info.xml` layout;
- add, replace, delete, unchanged and protected-path planning;
- apply of files, modes, symlinks, deletions, state recording, and keeping
  `/home`, boot, installer and dpkg-owned paths untouched;
- failed write restoring changed files and printing the snapshot rollback;
- `--help` and the helper docstring name a CD/DVD drive and `/dev/sr0`;
- source discovery, layer extraction and package delta reporting;
- real ISO data when `iso/celestial-5.2.1-rootless-amd64.iso` and
  `iso/celestial-5.2.2-rootless-amd64.iso` are present: plan and apply from
  the real 5.2.1 `50-celestial` layer to the real 5.2.2 layer, including
  `os-release` 5.2.1 -> 5.2.2.

The Recovery screen gate checks the new helper, its executable mode, Python
compile, and the **Update from ISO** control:

    bash scripts/check-recovery-mode.sh

Not covered here: a full QEMU install, snapshot and rollback run, because the
current environment is non-root and cannot mount Btrfs. The scripted test uses
a fake installed root and a fake snapshot function for the write and failure
paths, plus real ISO layer files for the content comparison.
