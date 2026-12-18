# Celestial Hub

**Celestial Hub** brings updates, snapshots and recovery together in one
graphical app on the installed Celestial desktop. It uses the GTK3 and
PyGObject stack that is already in the image (the Celestial Recovery screen
uses the same stack), so it adds no packages and no ISO size.

![Updates tab](01-updates.png)

## Open it

- **Application menu:** System → Celestial Hub. The menu entry is
  `/usr/share/applications/celestial-hub.desktop`.
- **Desktop launcher:** the **Celestial Hub** icon on the installed desktop
  (`/etc/skel/Desktop/celestial-hub.desktop`).
- **Terminal:** `celestial-hub` (or `celestial-hub --page snapshots`).
- **From Celestial Recovery:** the Troubleshoot page mentions where to find
  Celestial Hub on the installed desktop. Celestial Recovery also has the
  same recovery tools when the desktop cannot start.

The app has three tabs. Keys **Ctrl+1**, **Ctrl+2** and **Ctrl+3** switch
tabs, **F5** reloads the current tab, **Tab** moves between controls,
**Enter** or **Space** activates a focused control, and **Esc** closes a
dialog. Every control has a visible text label.

## Updates tab

- Shows the pending package updates from `apt list --upgradable` (read-only,
  no root).
- **Reload pending list** rereads the cached package list.
- **Refresh package lists...** runs `apt-get update` after a confirmation.
- **Install updates...** shows the pending packages and asks for one clear
  confirmation. It runs `apt-get update` and `apt-get -y full-upgrade`.
- The tab says clearly that a snapshot is taken first: the existing apt hook
  `/etc/apt/apt.conf.d/80celestial-pre-update-snapshot` runs
  `/usr/local/sbin/celestial-pre-update-snapshot` before `dpkg` changes any
  package. No second snapshot logic is duplicated.
- Progress and output stream into the **Progress and result** box. On
  success the result names the new pre-update snapshot (when one was taken)
  and says how to undo with that snapshot.

## Snapshots tab

![Snapshots tab](02-snapshots.png)

- Lists the snapshots from `/.snapshots` newest first with **number, date,
  description, usable status and a last good mark**.
- A snapshot is usable when it has `info.xml`, is read-only and holds `/etc`
  and a kernel with its matching initrd, matching
  `celestial-last-good-snapshot`. Snapshots in `bad_snapshots` of the boot
  guard state are shown as unusable. The **last good** mark comes from
  `/usr/local/sbin/celestial-last-good-snapshot`, the same helper that
  generates the GRUB entry.
- A banner explains the GRUB **Celestial (last good snapshot)** entry: pick
  it in the boot menu to boot the newest usable snapshot read-only.
- **Create snapshot...** confirms, then runs `snapper -c root create` with
  the description `manual-<time> via Celestial Hub`.
- **Roll back to selected snapshot...** is enabled only for a usable
  snapshot. The confirmation shows the snapshot, the target device, what
  changes (`@` is replaced, the old root is kept as `@.rolledback-<time>`, a
  read-only safety copy is kept as `@.before-rollback-<time>`), what stays
  (`/home`, logs, snapshots, EFI) and how to undo. **Cancel** is the default
  button. After it finishes, the result says to reboot; the old root is kept.
  The rollback uses `/usr/local/sbin/celestial-recovery-target rollback`,
  which calls `/usr/local/sbin/celestial-snapshot-rollback --top`.
- Read-only viewing and listing need no root.

## Recovery tab

![Recovery tab](03-recovery.png)

- **Celestial Recovery (GRUB boot menu):** explains the GRUB entries and
  offers **Set next boot to Celestial Recovery...**. After a clear
  confirmation it sets the one-shot GRUB variable
  `next_entry=celestial-recovery` with `grub-editenv`, and shows how to undo
  it (`sudo grub-editenv /boot/grub/grubenv unset next_entry`).
- **System health:** runs `/usr/local/bin/celestial-health-report` without
  root (read-only) and displays the summary and each check as a readable
  row with its `[OK]`, `[PROBLEM]` or `[NOT AVAILABLE]` state and detail
  lines. **Check again** reruns it. **Run full check as administrator...**
  runs the same read-only helper as root so the kernel log and Btrfs checks
  are complete.
- **Refresh Celestial:** explains what it keeps and replaces and that it
  must run from the live ISO or Celestial Recovery medium (it refuses a
  mounted target). It says how to open it: Celestial Recovery → Troubleshoot
  → Refresh Celestial (key **R**), or `sudo celestial-refresh plan` and
  `sudo celestial-refresh apply --yes`, and offers the same
  **Set next boot to Celestial Recovery...** button.
- **Update from ISO:** explains that it updates Celestial-owned files from a
  newer ISO, takes a snapshot first and leaves `/home`, `/boot`, the kernel,
  firmware, the boot loader and packages alone. **Choose ISO and update...**
  picks a `.iso` file, runs `celestial-iso-update plan --source FILE`
  (read-only), shows the plan in a confirmation with what changes, what
  stays and how to undo, then runs `celestial-iso-update apply --source FILE
  --yes` in a progress dialog with a log and result. After success it says
  to run `sudo update-grub` and `sudo update-initramfs -u -k all`, then
  reboot, and names the snapshot rollback point.

## Safety and authentication

- Read-only views (pending updates, snapshot list, last-good mark, health
  report, plan) run as the desktop user without root.
- Privileged actions go through `/usr/local/sbin/celestial-hub-helper` with
  `pkexec`, so Plasma shows the standard administrator password prompt. The
  helper only runs fixed commands with validated arguments and never a
  shell string.
- Destructive actions (`update`, `rollback`, `iso-apply`, `recovery-next`,
  `refresh-lists`, manual `snapshot`) refuse to run without `--yes`. The app
  asks its own confirmation dialog first, with **Cancel** as the default
  response, and passes `--yes` only after the user agrees.
- Every destructive confirmation shows what changes, what stays and how to
  undo. Results repeat the undo path and snapshot number where relevant.
- The helper reuses the existing Celestial tools: the apt pre-update
  snapshot hook, `snapper`, `celestial-recovery-target`,
  `celestial-snapshot-rollback`, `celestial-iso-update` and
  `celestial-health-report`.

## Files

| Path | Purpose |
|---|---|
| `/usr/local/bin/celestial-hub` | GTK3 app |
| `/usr/local/sbin/celestial-hub-helper` | root helper for `pkexec` actions |
| `/usr/share/applications/celestial-hub.desktop` | app menu entry |
| `/etc/skel/Desktop/celestial-hub.desktop` | desktop launcher |
| `/usr/share/icons/hicolor/scalable/apps/celestial-hub.svg` | Celestial icon |
| `tests/test-celestial-hub.sh` | fast tests |

The app and helper are in `config/includes.chroot`, so the normal live-build,
rootless build and Calamares install paths add them to the ISO and the
installed system. The existing `celestial-iso-update` allow list delivers
them to installed 5.2.x systems too. No package list changes.

## Tests

    bash tests/test-celestial-hub.sh
    # or: make test_celestial_hub

The test checks both Python files compile and are executable, the health
report parser, pending-update parser, snapshot list rules (usable, unusable
reasons, last-good mark), all confirmation texts (snapshot-first note,
changes, undo), the root helper with mock commands (`apt-get`, `snapper`,
`grub-editenv`, `celestial-recovery-target`, `celestial-iso-update`,
`celestial-health-report`), refusal without `--yes`, ISO path validation,
desktop entries and icon, the Celestial Recovery mention, and that
`celestial-iso-update` does not deny the new paths.

## Verification

The app was launched on the desktop display with a demo snapshot set and
mock health/apt data, and the three tab screenshots above were rendered
from the real GTK widget tree. The snapshots show:

- Updates: 3 pending packages, snapshot-first note, install button.
- Snapshots: 4 snapshots, #4 marked unusable (`marked bad by boot guard`),
  #3 marked **last good** and selected, rollback button enabled.
- Recovery: Celestial Recovery section, health summary and readable rows
  with `[OK]`, `[PROBLEM]` and `[NOT AVAILABLE]`, then Refresh Celestial
  and Update from ISO below the scroll.

Not verified here: a real `pkexec` update, rollback, ISO apply or boot into
Celestial Recovery on a booted Celestial image; those need an installed
Celestial Btrfs system with administrator rights. The helper commands are
covered by the mock tests above, and the UI flow is covered by pure-helper
tests and the screenshots.

## Limits

- Pending updates come from the package lists apt last downloaded. Press
  **Refresh package lists...** first on a fresh install.
- Refresh Celestial is explained and scheduled into Celestial Recovery, not
  run from the running desktop, because the existing helper refuses a
  mounted target.
- Update from ISO applies Celestial-owned files only. Kernel, firmware and
  package changes from the ISO are reported in the plan and not applied.
- A rollback replaces the disk's root immediately, but the running session
  continues on the old root until reboot; the confirmation says this.
- Health checks that need root (kernel log, Btrfs) show **NOT AVAILABLE**
  in the unprivileged run; use **Run full check as administrator...**.
