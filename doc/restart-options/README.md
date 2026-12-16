# Restart options: build and verification notes

This directory holds the verification record for the **Restart options**
feature (`restart-options` branch). The feature itself is documented in
`doc/md/restart-options.md`.

> Follow-up (`login-restart` branch): the SDDM login-screen **Restart options**
> button and the crash-screen **Restart options** pages are implemented and
> verified in `doc/login-restart/README.md`. The note below about skipping the
> login-screen menu describes only the earlier branch.

Test date: 2026-12-16. The tests ran on an installed Celestial system in QEMU,
installed with Calamares from the final rootless release ISO
(`iso/celestial-5.0.0-rootless-amd64.iso`). All checks passed.

## Build and gates

The release ISO was built with:

```bash
./scripts/build-iso-rootless.sh \
  --reference /home/ob/Projects/Celestial/iso/celestial-5.0.0-rootless-amd64.iso \
  --work /var/tmp/celestial-restart-rootless --release
```

The build ran all seven gates on the sealed `filesystem.squashfs` and passed
(`build-gates.log`):

- `check-special-modes`: OK (26 required paths, 19 setuid/setgid)
- `check-package-manifest`: OK (2029 packages)
- `check-image-hygiene`: OK
- `check-desktop-entries`: OK (170 entries)
- `check-fast-startup`: OK
- `check-recovery-mode`: OK
- `check-restart-options`: OK

Source-mode gate:

```bash
./scripts/check-restart-options.sh
```

## ISO and package size cost

- Final release ISO: **2,113,929,216 bytes** (1.97 GiB; under the 2 GiB
  release limit), squashfs 1,697,984,512 bytes, 2029 packages.
- Reference ISO used as the base: 2,011,299,840 bytes, squashfs
  1,440,452,608 bytes. The 102,629,376-byte ISO difference is not only this
  feature: it also includes the rootless repack/compression difference and
  base-tree changes between the reference image and this branch. Use the
  package and initrd measurements below for the feature cost.
- Added package files measured in the image: **2,675,586 bytes** installed:
  - `kexec-tools` 278,554 B
  - `kdialog` 214,086 B
  - `libkf6dbusaddons-bin` 32,597 B
  - Xen runtime libraries pulled in by kexec-tools: 2,150,349 B
    (`libxenmisc4.20`, `libxencall1`, `libxendevicemodel1`, `libxenevtchn1`,
    `libxenforeignmemory1`, `libxengnttab1`, `libxenhypfs1`, `libxenstore4`,
    `libxentoollog1`)
- `kexec-tools` postinst regenerated the rootfs `/boot/initrd.img`:
  91,400,280 -> 109,458,273 bytes (**+18,057,993 bytes**). The live
  `/live/initrd.img` inside the ISO stayed 91,400,280 bytes.

## QEMU verification

Install log: `install.log` (Calamares install from the final ISO passed).
Test harness:

```bash
./scripts/smoke-restart-options.sh \
  -o /var/tmp/celestial-restart-verify iso/celestial-5.0.0-rootless-amd64.iso
```

The harness ran against the installed disk only (it skipped the install
stage because the disk already existed). Result: **61 PASS, 0 FAIL**, exit 0
(`smoke-test.log`). The final QEMU run covered:

- **Command line and dry-run:** `--list` has all five levels in order and the
  disabled Celestial Recovery hook entry. `--dry-run` prints the plan for
  every level and needs no admin password; the kernel plan shows
  `/usr/sbin/kexec -l /boot/vmlinuz-...` followed by `/usr/sbin/kexec -e`, and
  the command line has no `BOOT_IMAGE`. The helper refuses direct non-root
  action.
- **Polkit:** `pkaction` shows the four named actions with
  `auth_admin_keep`; the rule file is installed. Testing pkexec on
  `/usr/libexec/celestial-restart-helper` from the graphical session opened
  the standard KDE polkit dialog: "Authentication is needed to run
  `/usr/libexec/celestial-restart-helper ...` as the super user"
  (`restart-03a-polkit.png`). Pressing Escape cancelled it, and the boot ID
  stayed the same. (The screenshot also has a KDE crash-handler window
  behind the polkit dialog from the test's forced SDDM restart; the later
  Plasma check on a clean boot passed.)
- **GUI menu:** the kdialog menu opened on the Plasma desktop with all five
  choices and the disabled Recovery entry (`restart-02-menu.png`), and
  selecting **Restart userspace** opened the confirmation dialog
  (`restart-03-confirm.png`). Cancelling it restarted nothing.
- **Restart Plasma:** both the systemd user service
  (`plasma-plasmashell.service`) and the `kquitapp6`/`kstart` fallback
  returned 0. The plasmashell PID changed while the running Dolphin PID
  stayed the same (`restart-04-plasma.png`).
- **Restart SDDM:** sddm PID 895 -> 2333, the graphical plasma PID
  2159 -> 2558, the session's app closed, and `systemd-journald` PID and the
  kernel boot ID stayed the same. SDDM and the desktop came back
  (`restart-05-sddm.png`).
- **Restart userspace (Soft Reboot Low):** `systemctl soft-reboot` ran, the
  kernel boot ID and kernel version stayed the same while uptime grew, and
  SDDM and Plasma came back (`restart-06-soft-reboot.png`).
- **Restart kernel (Soft Reboot High):** with a bad kernel image the helper
  printed `kexec could not load the kernel; nothing was restarted`, exited
  1, and the boot ID stayed the same. With the installed kernel it loaded
  `/boot/vmlinuz-6.12.118+deb13-amd64`, ran `kexec -e`, booted a new kernel
  instance (new boot ID), and the new `/proc/cmdline` matched the old one
  token for token minus `BOOT_IMAGE=`. SDDM and Plasma came back
  (`restart-07-kexec.png`).
- **Full restart:** `systemctl reboot` ran, the boot ID changed, and SDDM and
  Plasma came back (`restart-08-full-restart.png`).
- **Recovery hook:** the Recovery entry prints that Celestial Recovery is a
  GRUB boot menu entry and does not start a recovery environment.

## Limits and what is still open

- **Real hardware kexec is not tested.** QEMU KVM has no Secure Boot and no
  kernel lockdown. kexec needs `kexec-tools`, a kernel built with kexec, and
  kernel lockdown off (`/sys/kernel/security/lockdown` not showing
  `[integrity]` or `[confidentiality]`). Secure Boot can enable lockdown and
  refuse kexec. The helper checks lockdown and reports the error without
  rebooting. On real hardware, firmware stays loaded (this is not a cold
  power cycle), and some drivers or devices may not reset cleanly without a
  full restart.
- **Live-medium kexec path is implemented but not tested** in this run; the
  QEMU checks used the installed system. The helper looks for
  `/boot/vmlinuz-$(uname -r)` first, then `/run/live/medium/live/vmlinuz` and
  `/live/vmlinuz` on the live medium.
- **SDDM login-screen menu was skipped on this branch.** The Breeze theme
  ships fixed action buttons in its package-owned QML; Celestial only
  overrides `theme.conf` here. This is implemented in the `login-restart`
  follow-up with a separate Celestial theme folder and a PAM root helper; see
  `doc/login-restart/README.md`. Other screens can call
  `celestial-restart-options LEVEL --yes` or the helper directly.
- **Fast-build path not run** for this feature; the rootless release build
  and all seven gates ran, and the fast-build script was wired into the new
  gate.
- **Installed-vs-live polkit:** the test above is on the installed system.
  The live medium keeps its documented passwordless live user rule, as for
  other actions.
- User still needs to: test **Restart kernel** on real hardware (with Secure
  Boot state noted), review and merge the `restart-options` branch when
  ready. Nothing was pushed or merged.

## Files in this directory

- `build-gates.log`, `install.log`, `smoke-test.log` - full outputs.
- `restart-*.png` - screenshots: desktop, menu, confirmation, polkit prompt,
  and the state after each restart level.
- `cli.log`, `polkit.log`, `plasma.log`, `sddm.log`, `auth-check.log`,
  `kfail.log`, `kexec-after.log`, `soft-after.log`, `full-after.log` -
  guest-side evidence logs from the final run.
