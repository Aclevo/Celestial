# Celestial Recovery

Celestial Recovery is a small screen for the times when Celestial does not
start: a failed update, a broken boot loader, a file system that needs a check.
It also undoes a change by restoring a snapshot.

It is not a second image. The boot entry boots the same live image with one
extra kernel option, `celestial.recovery=1`. That option starts the recovery
screen and switches the Plasma session off, so the ISO keeps its size.

The kernel panic crash screen (`doc/crash-screen.md`) is separate: it boots in
a kexec crash kernel after a panic. Its kernel flags are `crashkernel=`, `oops=panic`
and `panic=30`; they do not change the recovery entry.

## Start it

1. Start the computer from the Celestial medium.
2. In the boot menu, pick **Celestial Recovery**. The hotkey is **R**.
3. Wait for the screen. Plasma does not start.

The normal entries are unchanged: "Live" and "Install Celestial (Calamares)"
do not carry the option, so a normal boot is not affected. The recovery screen
writes nothing to the medium.

To leave recovery, pick a normal entry on the next boot, or use **Restart**.
After a snapshot restore, the normal entry boots the restored system.

## The screen

Six tiles, in two columns:

| Tile | What it does |
|---|---|
| Restore to a snapshot | Lists the snapper snapshots of the installed system, restores one |
| Repair the system | Boot loader, file system, initramfs |
| Terminal | A command line as the live user (`user`), or as root when no live user is there |
| Root shell | A command line as root |
| System logs | The journal and the log files of the installed system |
| Reinstall Celestial | Starts the normal installer |

**Restart** and **Shut down** are at the bottom right.

Keys: **1** to **6** open the tiles in order, **Esc** goes back.

## A task that changes a disk

Every task that writes to the installed disk does the same three things first:

1. It finds the installed Celestial system. The home page shows the result:
   device, disk, kernel, snapshot count and free space.
2. It shows that target on the page of the task.
3. It asks one clear yes: a button labelled **Yes, ...**. **Cancel** is the
   other button.

Nothing is written before the yes. The log of every command, its exit code and
its output is in `/run/celestial-recovery/session.log`, which the **Recovery
session log** entry of the System logs tile shows.

### The disk it never touches

The recovery screen finds the medium it booted from in `/run/live/medium`, and
it refuses that disk and all of its partitions. A USB stick that carries the
ISO is therefore never a candidate, and neither is the CD-ROM drive. The check
runs for every task, not once at start-up.

The other way round, a disk is only a candidate when it holds the Celestial
marker on its `@` subvolume: `/etc/fstab`, `/etc/celestial` and
`/etc/os-release` with `ID=celestial`. A disk that is mounted is skipped. When
two disks carry Celestial, the screen names both and refuses to guess.

## Restore to a snapshot

The list comes from `/.snapshots` on the installed disk: number, date,
description and type. The description is the reason snapper recorded, for
example `after install` or the `apt` pair. The newest snapshot that can be
restored is selected.

The restore:

1. Mounts the btrfs top level of the installed disk read-write. No `@` is
   mounted, so nothing is in use.
2. Checks that `@` exists and that the snapshot is read-only and holds `/etc`
   and a kernel.
3. Copies the current root to `@.before-rollback-<time>`, read-only.
4. Renames `@` to `@.rolledback-<time>`.
5. Makes a writable copy of the snapshot as the new `@`.
6. Unmounts. The screen offers **Reboot now**.

Only `@` changes. `@home`, `@snapshots`, `@log`, `@cache`, `@tmp`, `@opt`,
`@srv` and `@swap` stay as they are.

What this means:

- **Home files stay.** A root snapshot does not cover `/home`, so a restore
  does not bring back a deleted home file.
- **`/var/log` keeps the newer content**, because it is the separate `@log`
  subvolume.
- **The EFI partition keeps the newer boot loader.** It is a separate vfat
  partition, not part of `@`. Use **Repair the boot loader** when an update
  also replaced the boot loader.
- **The two old roots stay** until you remove them. They are not mounted. From
  a terminal:
  `btrfs subvolume delete /path/to/top/@.rolledback-* /path/to/top/@.before-rollback-*`

The restore does not use `snapper rollback` and does not change the btrfs
default subvolume. Celestial boots `@` by name (`subvol=@` in fstab and
`rootflags=subvol=@` on the kernel line), so the swap of the subvolumes is
enough and every path stays valid.

## Repair the system

All three tasks show the target and ask for a yes.

**Repair the boot loader.** Mounts `@`, `@snapshots` and the EFI partition,
binds `/dev`, `/proc`, `/sys` and `/run`, then runs inside the installed
system:

- EFI: `grub-install --target=x86_64-efi --efi-directory=/boot/efi
  --bootloader-id=celestial --recheck`, then `efibootmgr -v`. If the NVRAM is
  read-only, it retries with `--no-nvram` and says so.
- BIOS: `grub-install --target=i386-pc --recheck /dev/<disk>`.
- Then `update-grub` (the locked wrapper) and `grub-script-check` on the new
  `/boot/grub/grub.cfg`.

**Check the file system.** Runs `btrfs scrub start -B` on the file system and
prints `btrfs device stats`. Then it unmounts and runs `btrfs check --readonly`.
A scrub writes a corrected block only when a second copy exists; on one disk it
finds errors and cannot repair them. There is no `btrfs check --repair` button:
it can destroy data. Use a terminal and advice for that case.

**Rebuild the initramfs.** Runs `update-initramfs -u -k all` inside the
installed system. Only its `/boot` changes.

## Terminal, root shell and logs

The terminal and the root shell are in the recovery window. The terminal uses
the live account when there is one; the root shell is root. The screen is one
window because there is no window manager: a second window has no reliable
keyboard focus.

The log list has:

- the journal of this live boot,
- the recovery session log,
- the installed system's journal, when it has one,
- `/var/log/apt/history.log`, `/var/log/dpkg.log` and `/var/log/Xorg.0.log`
  from the installed system.

The installed system keeps its journal across reboots since the installer
writes `/etc/systemd/journald.conf.d/50-celestial-persistent.conf`, with
`Storage=persistent` and `SystemMaxUse=128M`. A system installed before that
change has no persistent journal, and the list says so. The live medium keeps
its journal in RAM.

The installed disk is mounted read-only for the logs and unmounted again.

## Reinstall Celestial

**Reinstall Celestial** starts the normal Calamares installer on the same
screen. The installer can erase the disk you choose in its own pages. If it
does not start, reboot and pick "Install Celestial (Calamares)" in the boot
menu.

## What it does not do yet

Phase 2 of this work is planned, not built: copy the live image and its kernel
to the installed disk, so recovery works without the medium. The plan copies
`live/vmlinuz`, `live/initrd.img` and `live/filesystem.squashfs` into a plain
directory at the btrfs top level of the installed disk, and adds a GRUB entry
that boots it with `celestial.recovery=1`.

That costs about **1.58 GB** of the installed disk: 12 MB kernel, 91 MB
initrd, 1.47 GB squashfs. It is not part of an install today. When phase 2
lands, this page states the cost, because an install then needs that much more
free space.

## The size

Phase 1 adds one package, `gir1.2-vte-2.91` (about 15 kB to download, 80 kB
installed), for the terminal widget. Everything else was already in the image:
GTK3, PyGObject, Xorg, xinit, snapper, btrfs-progs and the GRUB tools. The
screen and its helpers are about 50 kB. The release ISO is **1,890,271,232
bytes**, the same size as the image before this work. The `--test` ISO of the
same tree is 2,009,333,760 bytes, because it uses zstd instead of xz. The build
logs are `build-recovery-release.log` and `build-recovery-test7.log` in the
repository root.

## Release check

Everything below ran on the release ISO
`iso/celestial-5.0.0-rootless-amd64.iso`.

**The six gates.** They ran against `live/filesystem.squashfs` unpacked from
the release ISO (`release-gates.log`); the build ran the same six against the
packed tree. Every gate exited 0:

| Gate | Result |
|---|---|
| check-special-modes | OK: 26 required paths, 19 setuid/setgid files, ping unprivileged |
| check-package-manifest | OK: 2016 packages |
| check-image-hygiene | OK: 2016 packages, no build tooling, `/tmp` empty, no APT indexes or root residue |
| check-desktop-entries | OK: 168 application entries, every Exec and TryExec resolves |
| check-fast-startup | OK: 24 PASS |
| check-recovery-mode | OK: 33 PASS |

**The boot entries.** `release-boot-check.log` boots the release ISO once per
entry:

- **Live** boots to the Plasma X11 desktop: `PLASMASHELL=1`, `SDDM=active`, one
  user session on seat0. `release-live-plasma.png` (70,509 bytes) shows the
  desktop.
- **Celestial Recovery** opens the screen: `SDDM=inactive`,
  `RECOVERY=active`, `PLASMASHELL=0`, and the command line carries
  `celestial.recovery=1`. `release-recovery-home.png` (54,369 bytes) shows the
  six tiles. Only the ISO is attached, so the screen says "No installed
  Celestial system found"; that is correct for this boot.

**Install and check.** A full Calamares install and the check stage ran on the
release ISO; logs and screenshots are in `doc/release-verification/`:

- install: `PASS  Calamares started`, `PASS  the install finished`, Calamares
  wrote `completion: succeeded`, exit 0.
- check: 12 PASS, `FAILURES=0`, `OK (all checks passed)`, exit 0. The installed
  desktop screenshot is `10-installed-desktop.png`.

## Tests

The screen is tested with the QEMU harness:

    scripts/smoke-calamares-btrfs.sh --stage check   ISO   # install + check
    scripts/smoke-calamares-btrfs.sh --stage recovery -o doc/recovery-mode ISO

The recovery stage:

1. Photographs the boot menu.
2. Writes a marker file and makes a snapshot on the installed system.
3. Boots the ISO with `celestial.recovery=1`, waits for the screen, restores
   that snapshot through the screen, and photographs each page.
4. Boots the installed disk and checks with `verify-installed-btrfs.sh` that
   `@` is back, the marker is gone and the home file is still there.
5. Runs the three repair tasks on a copy of the installed disk, then boots the
   copy.
6. Boots with a blank disk and checks that the screen finds no system.

The recovery stage on the test ISO ended `OK (all checks passed)` with 15 PASS
and 0 FAIL (`recovery-run.log`); its screenshots are `20-...png` to
`35-...png` in this directory.

Boot logs are in this directory. The VM images live in `work/` and are not
committed.
