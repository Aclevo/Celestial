# Celestial Recovery

Celestial Recovery is a small screen for the times when Celestial does not
start: a failed update, a broken boot loader, a file system that needs a check.
It also undoes a change by restoring a snapshot.

It is not a second image. On the live medium, the boot entry boots the same
live image with one extra kernel option, `celestial.recovery=1`. That option
starts the recovery screen and switches the Plasma session off, so the ISO
keeps its size. An installed system also has a read-only Btrfs subvolume,
`@recovery`, with a copy of the live kernel, initrd and squashfs images. A
GRUB entry, **Celestial Recovery**, boots that copy without the medium. Both
ways show the same recovery screen.

The kernel panic crash screen (`doc/crash-screen.md`) is separate: it boots in
a kexec crash kernel after a panic. Its kernel flags are `crashkernel=`, `oops=panic`
and `panic=30`; they do not change the recovery entry.

## Start it

**From the live medium:**

1. Start the computer from the Celestial medium.
2. In the boot menu, pick **Celestial Recovery**. The hotkey is **R**.
3. Wait for the screen. Plasma does not start.

The normal entries are unchanged: "Live" and "Install Celestial (Calamares)"
do not carry the option, so a normal boot is not affected. The recovery screen
writes nothing to the medium.

**From the installed system:** pick **Celestial Recovery** in the GRUB menu,
or set the one-time entry by its stable id:

    grub-editenv /boot/grub/grubenv set next_entry=celestial-recovery
    # or: grub-reboot celestial-recovery

Other tools can call that id the same way; the menu entry id is
`celestial-recovery` and does not change. The entry is also written by
`/etc/grub.d/42_celestial_recovery` on every `update-grub`.

GRUB cannot write `grubenv` on btrfs, so the one-time value stays in the file
after the boot. Two small services clear it again: `celestial-recovery-once`
after a recovery boot and `celestial-grub-once` after a normal boot. On BIOS a
CMOS bit also makes the memtest entry one-time: the first boot sets the bit,
the next boot clears it and falls back to the normal entry. The memory test
helper recreates `grubenv` instead of editing it in place, so GRUB does not
stop with `sparse file not allowed`.

To leave recovery, use **Continue**, pick a normal entry on the next boot, or
use **Restart**. After a snapshot restore, the normal entry boots the restored
system.

## The screen

The top level is a Windows Advanced Startup style menu with four rows:

| Top level | What it does |
|---|---|
| Continue | Asks for a yes, then restarts to the installed Celestial system |
| Use a device | Lists the firmware boot menu and the USB/removable block devices; asks for a yes before restarting |
| Troubleshoot | Opens the task page below |
| Turn off | Asks for a yes, then powers the computer off |

**Troubleshoot** has ten tiles, in two columns, plus **Update from ISO or CD**
at the bottom right:

| Tile | What it does |
|---|---|
| Restore to a snapshot | Lists the snapper snapshots of the installed system, restores one |
| Repair the system | Boot loader, file system, initramfs |
| Terminal | A command line as the live user (`user`), or as root when no live user is there |
| Root shell | A command line as root |
| System logs | The journal and log files of the installed system, plus **Crash reports** |
| Reinstall Celestial | Starts the normal installer |
| Memory test | Arms the one-time GRUB entry `celestial-memtest` and restarts into memtest86+ |
| Disk health (SMART) | Runs a read-only `smartctl` check on the target disk |
| System health | Runs the read-only system health report (disks, services, memory, file system, free space) |
| Refresh Celestial | Reinstalls a fresh Celestial system from the medium and keeps `@home`, user accounts and files; see `doc/refresh-celestial.md` |
| Update from ISO or CD (bottom-right button, key **U**) | Updates Celestial-owned files from a newer ISO after a snapshot; the source can be an ISO file, a mounted ISO, or a CD/DVD drive; see `doc/iso-update.md` |

**Back** returns from Troubleshoot or Use a device to the top level; on task
subpages it returns to Troubleshoot. Keys: **1** to **4** select the top
level rows, **1** to **9** select Troubleshoot tiles in order, **R** opens
**Refresh Celestial**, **U** opens **Update from ISO or CD**, and **Esc** goes
back. The existing tasks, keys and confirmations keep their order and text;
**Restart** and **Shut down** are still on the pages that use them.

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

**Exception for installed recovery.** When recovery booted from the installed
disk's `@recovery` subvolume, `/run/live/medium` is that disk's btrfs top
level, not a removable medium. The screen detects this (the medium is btrfs
and holds `@recovery`) and allows that same disk as the target. It uses
`/run/live/medium` as a read-only top-level probe, so it does not mount the
disk read-write twice. Live ISO and USB safety is unchanged.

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

**Rebuild the initramfs.** Runs `celestial-initramfs` (dracut) for every
installed kernel inside the installed system; older installations that still
carry initramfs-tools use `update-initramfs -u -k all` instead. Only its
`/boot` changes.

## Terminal, root shell and logs

The terminal and the root shell are in the recovery window. The terminal uses
the live account when there is one; the root shell is root. The screen is one
window because there is no window manager: a second window has no reliable
keyboard focus. The screen sets the Adwaita cursor and turns off X screen
blanking and DPMS, so the pointer stays visible after idle.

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

### Crash reports

**System logs** has a **Crash reports** button at the bottom right. It opens a
page that lists the saved kernel crash reports and shows the selected file
read-only in a monospace text box. Files are truncated at 256 KiB with a note
when a report is larger.

The assumed shape, from `/var/log/celestial-crash/` on the installed system
(the writer is another chat's work):

- the directory is `/var/log/celestial-crash/`;
- the meta file is one of `meta`, `meta.txt`, `crash.meta` or `meta.info`
  (if present, it is the first row and is labelled **Meta file**);
- every other regular file in the directory is one crash report, one log file
  per crash;
- reports are sorted newest first by modification time;
- a missing directory shows a plain message, not an error.

On an installed Celestial system `/var/log` is the separate `@log` subvolume,
so `/var/log/celestial-crash/` is `@log/celestial-crash` at the btrfs top
level. The page reads that path first (with `@/var/log/celestial-crash` as a
fallback for a disk without `@log`) from the installed disk mounted read-only
at its btrfs top level using the same target helper as the other tasks, so it
works for both live-ISO and installed-disk recovery and writes nothing. The
System logs page reads the installed journal and log files from `@log` too.

## Hardware checks

Both hardware checks are under **Troubleshoot**. Each shows the target disk
and asks for a yes before doing anything.

**Memory test.** The screen writes the one-time GRUB variable
`next_entry=celestial-memtest` into the installed system's
`/boot/grub/grubenv` with `grub-editenv` (recreating the file so GRUB can read
it without a pause), then offers **Reboot now**. On BIOS the GRUB script sets a
CMOS bit on the first memtest boot and clears it on the next boot, so the
memtest entry runs once and the next boot returns to the normal entry.
`celestial-memtest` is a stable GRUB entry id generated by
`/etc/grub.d/42_celestial_recovery`; it boots `/@recovery/memtest.bin` on BIOS
or `/@recovery/memtest.efi` on EFI. memtest86+ was already in the image and
its binaries were already on the live ISO (`live/memtest.bin` 155,992 bytes
and `live/memtest.efi` 157,184 bytes, about 306 KiB total); the ISO and package
list do not grow.

**Disk health (SMART).** The helper runs only
`smartctl -H -A <disk>` on the target disk and never runs a test or writes to
the disk. The page shows the target device, the overall health result and the
key SMART attributes. If the VM or disk does not support SMART, the output and
the exit code are shown and the screen stays usable. `smartmontools` was
already in the image (about 1.1 MB `smartctl`); the package list does not grow.

**System health.** The **System health** tile opens a page with a short
summary at the top and the details below. It runs
`/usr/local/bin/celestial-health-report` in read-only mode; no confirmation is
needed because nothing is changed. **Check again** reruns the report and
**Back** returns to Troubleshoot. The same command runs from a terminal (as
root for all checks, or with `sudo`):

    celestial-health-report

It prints a `Summary:` line, then one section for each check with `[OK]`,
`[PROBLEM]` or `[NOT AVAILABLE]` and indented detail lines. The checks are:

| Check | What it reads |
|---|---|
| Disk health (SMART/NVMe) | `smartctl -H` for each whole disk, with `nvme smart-log` fallback for NVMe |
| Failed systemd services | `systemctl --failed --no-legend --plain` on the running system |
| Memory and hardware errors (kernel log) | `dmesg` (or `journalctl -k -b`) matched for machine check, hardware, memory, ECC and PCIe errors |
| File system and disk errors (Btrfs/kernel) | `btrfs device stats` on mounted Btrfs file systems, plus Btrfs and disk I/O errors in the kernel log |
| Low disk space | `df -Pl` local file systems at 90% or more full |

Every command is read-only: the report never runs a SMART test, never mounts
or writes a disk, never runs scrub or repair, and never changes a service. If a
tool is missing, the hardware does not report SMART data, or the kernel log
cannot be read, that check says **not available** and the other checks still
run. A not-available check is not counted as a problem. The report uses tools
already in the image (`smartmontools`, `systemd`, `util-linux`, `btrfs-progs`,
`coreutils`) and adds no package; the helper is a shell script of a few
kilobytes.

Limits: in a live recovery boot the service and kernel-log checks describe the
running live system, not the installed disk's system, and there is usually no
mounted Btrfs file system to read there. The installed disk is still covered
by the SMART/NVMe check. On an installed Celestial system the command covers
the running installed system, including its mounted Btrfs root.

## Recovery on the installed disk

During a Calamares install, the target-setup script runs
`/etc/calamares/scripts/celestial-recovery-install.sh` inside the target chroot.
The Calamares mount module bind-mounts `/run/live/medium` into the target so
the script can copy the files that are already on the live image:

1. Find the target btrfs device from `/` in `/proc/self/mountinfo`.
2. Mount its top level (subvolid 5) on a temporary directory under `/run`.
3. Create `@recovery` with `btrfs subvolume create`.
4. Copy `live/vmlinuz`, `live/initrd.img`, every `live/*.squashfs` image, and
   `memtest.bin` / `memtest.efi` when present into `@recovery` (kernel and
   initrd at the subvolume root, squashfs images under `live/`).
5. Set the subvolume read-only (`btrfs property set -t s ... ro true`).
6. Add the fstab line
   `UUID=<uuid> /recovery btrfs ro,noatime,compress=zstd:3,subvol=@recovery 0 0`
   and create the empty `/recovery` directory in `@`.
7. Write `/etc/celestial/recovery-installed` (and
   `/etc/celestial/recovery-memtest` when the memtest files were copied).

The files cost about **1.80 GB** (1,801,897,840 bytes, 1.68 GiB) on the
installed disk, at the btrfs top level next to `@`, `@home`, `@snapshots`,
`@log` and the rest. On the release image that is 12,179,392 bytes kernel,
91,400,280 bytes initrd, 1,698,004,992 bytes `filesystem.squashfs` and
313,176 bytes memtest86+ (`memtest.bin` 155,992 + `memtest.efi` 157,184). The
ISO does not grow from the installed copy: every byte is copied from files
already on the live image, and the new scripts add only a few kilobytes. The
merged release `filesystem.squashfs` is 1,698,004,992 bytes, 8,192 bytes larger
than the 1,697,996,800-byte base squashfs, with 7 changed paths in the layer.

GRUB entry generated by `/etc/grub.d/42_celestial_recovery`:

    menuentry 'Celestial Recovery' --id celestial-recovery --class celestial --class gnu-linux --class os {
      search --no-floppy --fs-uuid --set=root <uuid>
      linux /@recovery/vmlinuz boot=live config live-media-path=@recovery/live celestial.recovery=1 quiet
      initrd /@recovery/initrd.img
    }

It also writes `celestial-memtest`. `live-media-path=@recovery/live` lets
live-boot find the squashfs images inside `@recovery` when it mounts the
disk's btrfs top level read-only. The live-ISO boot entries are unchanged.

## Reinstall Celestial

**Reinstall Celestial** starts the normal Calamares installer on the same
screen. The installer can erase the disk you choose in its own pages. If it
does not start, reboot and pick "Install Celestial (Calamares)" in the boot
menu. When the installer finishes, the screen offers **Reboot now**. If you
cancel the installer, the screen says **Reinstall cancelled** and offers
**Back to Recovery Options**, which returns to the main Celestial Recovery
menu (Continue, Use a device, Troubleshoot, Turn off); it does not claim
success and does not reboot. A failed installer also offers **Back to Recovery
Options**. Calamares exits with
status 0 on cancel, so a marker written by the last install job
(`/run/celestial-recovery/install-complete`) tells a finished install from a
cancelled one.

## Refresh Celestial

**Refresh Celestial** is on the **Troubleshoot** page. It installs a fresh
Celestial root (`@`) from the running medium and keeps the `@home` subvolume,
user accounts, home files, `/root`, `/etc/sudoers.d`, a few system settings
and the data subvolumes (`@log`, `@cache`, `@tmp`, `@opt`, `@srv`, `@swap`
and `@snapshots`). It shows what will be kept and what will be replaced,
takes a read-only snapshot of `@` first, builds the new root in a staging
subvolume, and swaps it into place only when it is bootable. A missing or
different layout is refused with no changes. A cancelled or failed refresh
offers **Back to Recovery Options** and returns to the main menu without a
reboot. The full design, safety rules, limits and tests are in
`doc/refresh-celestial.md`.

## The size

Phase 1 adds one package, `gir1.2-vte-2.91` (about 15 kB to download, 80 kB
installed), for the terminal widget. Everything else was already in the image:
GTK3, PyGObject, Xorg, xinit, snapper, btrfs-progs and the GRUB tools. The
screen and its helpers are about 50 kB. The release ISO is **2,113,929,216
bytes**; the recovery layer adds only a few kilobytes to the squashfs, and the
installed `@recovery` copy is made from files already on the live image, so the
ISO does not grow from the installed copy. The release `filesystem.squashfs` is
1,698,004,992 bytes, 8,192 bytes larger than the 1,697,996,800-byte base
squashfs, with 12 changed paths in the layer. The build log is
`/var/tmp/celestial-recovery-release-build.log`.

## Release check

Everything below ran on the release ISO
`iso/celestial-5.0.0-rootless-amd64.iso`.

**The six gates.** The final release build (`/var/tmp/celestial-recovery-release-build.log`)
ran all six against the packed tree; every gate exited 0:

| Gate | Result |
|---|---|
| check-special-modes | OK: 26 required paths, 19 setuid/setgid files, ping unprivileged |
| check-package-manifest | OK: 2016 packages |
| check-image-hygiene | OK: 2016 packages, no build tooling, `/tmp` empty, no APT indexes or root residue |
| check-desktop-entries | OK: 168 application entries, every Exec and TryExec resolves |
| check-fast-startup | OK: 24 PASS |
| check-recovery-mode | OK: 60 PASS |

**Install and check.** A full Calamares install on the release ISO completed
`OK (all checks passed)` in `/var/tmp/celestial-recovery-rel-install.log`
(installed disk `/var/tmp/celestial-recovery-rel/work/installed.qcow2`). The
final release ISO was then rebuilt with the last GUI and one-time fixes:
2,113,929,216 bytes, release `filesystem.squashfs` 1,698,004,992 bytes (+8,192
bytes over the base, 12 changed paths). The release-install disk was not
reinstalled after that final rebuild; installed recovery was tested on the test
install and with the final ISO as a live recovery boot.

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

Earlier release ISO checks: a full Calamares install and check stage ran with
12 PASS, `FAILURES=0`, `OK (all checks passed)`; screenshots are in
`doc/release-verification/`. The recovery-installed checks below supersede the
old six-tile recovery screenshots.

## Tests

The screen is tested with the QEMU harness:

    scripts/smoke-calamares-btrfs.sh --stage check   ISO   # install + check
    scripts/smoke-calamares-btrfs.sh --stage recovery -o doc/recovery-mode ISO

The health report has a fast test with mocked command output (no ISO, no root):

    tests/test-health-report.sh

It covers a healthy system, all five problem checks, missing tools and
unsupported hardware (`not available`), missing `smartctl`, the NVMe fallback
and a kernel Btrfs error. The recovery gate (`scripts/check-recovery-mode.sh`)
also checks that the helper is executable and parses, that the screen calls it,
and that the System health tile is present.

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
and 0 FAIL (`recovery-run.log`). The `recovery-installed` stage is in
`scripts/smoke-calamares-btrfs.sh`; its checks were exercised manually in QEMU
on the test install and the final release ISO:

- `@recovery` on the test install: exists at the btrfs top level, `ro=true`,
  1,819,972,903 bytes; `vmlinuz`, `initrd.img`, `live/00-base.squashfs`,
  `live/filesystem.squashfs`, `memtest.bin` and `memtest.efi` are present; the
  fstab line, markers and both GRUB entries are present.
- The installed GRUB entry `celestial-recovery` booted from `@recovery` with
  the expected `/proc/cmdline` and showed the top menu, Use a device, all eight
  Troubleshoot tiles, System logs and Crash reports.
- Crash reports on the final release ISO show **Meta file (meta)** and both
  saved reports (`crash-20261216-070000.log`, `crash-20261216-060000.log`) from
  `@log/celestial-crash`; the earlier blank-row bug is fixed.
- Disk health ran read-only `/usr/bin/smartctl -H -A /dev/sda` and showed
  `SMART overall-health self-assessment test result: PASSED`.
- Memory test showed the target and armed `next_entry=celestial-memtest`;
  `celestial-memtest` started memtest86+. The recovery-once service cleared
  `next_entry` after a recovery boot: the next boot went to the normal GNU/Linux
  entry, not memtest.
- Turn off powered the VM off. Continue and Use a device pages and confirmations
  were checked; their final restart actions were not rerun end-to-end in this
  pass.
- BIOS one-time memtest uses a CMOS bit. QEMU cold starts reset CMOS, so the
  one-time fallback was observed within the GRUB logic but not across separate
  QEMU processes; real BIOS reboots keep CMOS.

Boot logs and final-ISO screenshots are in `/var/tmp/celestial-recovery-ri2/`.
The VM images live in `work/` and are not committed.
