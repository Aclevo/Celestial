# Login-screen and crash-screen Restart options: build and verification

Historical note: this directory records the v5.2 `login-restart` work. The
kernel panic crash screen was later unified with the userspace Crash Screen
Command in the `fix-crash-sysrq` change (dark screen, stop code `KERNEL_PANIC`,
same three Restart options rows); see `doc/crash-screen.md` and
`doc/crash-screen-verification/README.md` for the current behaviour and files.

This directory records the **v5.2 follow-up** on branch `login-restart`
(created from `main` at `a78df92f`): the **Restart options** button on the
Celestial SDDM login screen and the **Restart options** page on both crash
screens. The feature is documented in `doc/md/restart-options.md`,
`doc/crash-ui/README.md` and `doc/crash-screen.md`.

Test date: 2026-12-16. Nothing was pushed or merged.

## What was done

- **Celestial SDDM theme** at `/usr/share/sddm/themes/celestial` (a separate
  folder derived from the Debian Breeze theme; the packaged Breeze files are
  untouched). `Current=celestial` in `/etc/sddm.conf.d/10-celestial.conf`.
  - `Main.qml` adds a **Restart options** ActionButton to both login action
    lists (user list and username prompt).
  - `RestartOptions.qml` lists **Restart userspace (Soft Reboot Low)**,
    **Restart kernel (Soft Reboot High)**, **Restart SDDM** and **Full
    restart**, with plain-word descriptions and a Back button.
  - `Login.qml` exposes `selectedUserName` so the page asks for the password of
    the selected account.
- **Login-screen authentication path** (no polkit agent runs before login):
  `/usr/libexec/celestial-greeter-restart` asks for the administrator password
  with `kdialog --password` and pipes it on standard input to the root helper
  `/usr/libexec/celestial-sddm-auth`. The helper checks that the account is in
  the `sudo` group, verifies the password with PAM
  (`/etc/pam.d/celestial-restart`, `pam_unix.so`), then runs the existing
  `/usr/libexec/celestial-restart-helper ACTION` as root. The password is
  never in argv or the process list. `celestial-sddm-auth` is the only new
  privileged file (`4755 root root` in `config/special-modes.list`); it is
  built by `scripts/build-sddm-auth.sh` in pinned `debian:13.8`.
- **Userspace crash screen** (`celestial-crash-screen`, runs as root): **O**
  opens a Restart options page from the main or details screen, with
  **Restart userspace**, **Restart kernel** and **Full restart**. Up/Down (or
  1/2/3) selects, Enter runs, R still restarts at once, Esc goes back. It calls
  `/usr/libexec/celestial-restart-helper` directly (`userspace`, `kernel`,
  `reboot`); errors stay on the page. `--options-view` renders the page for
  tests.
- **Kernel panic crash screen** (`config/crash-screen/crash-screen.c`, PID 1
  in the crash initrd, rebuilt with `scripts/build-crash-screen.sh`): **O**
  opens its keyboard Restart options page from the main or details screen with
  **Full restart (normal boot)** and **Power off**. The 30 s countdown keeps
  running and still defaults to a normal reboot; choosing Power off calls
  `reboot(RB_POWER_OFF)`. It deliberately does not list the userspace or kexec
  levels: the panic crash initrd has no systemd, no restart helper and no
  `kexec-tools`, inside the fixed 128 MB crash reservation. The page says so.
- Gates extended: `scripts/check-restart-options.sh` checks the theme, QML,
  PAM stack, greeter runner, helper mode and `Current=celestial`;
  `scripts/check-crash-ui.sh` checks the options page in both crash screens
  and the binary strings.
- No packages were added. The package list of the new ISO is identical to the
  reference ISO (2032 packages, `diff` empty).

## Build, gates and size cost

Release build:

```bash
./scripts/build-iso-rootless.sh \
  --reference /home/ob/Projects/Celestial/iso/celestial-5.0.0-rootless-amd64.iso \
  --work /var/tmp/celestial-loginrestart-build --release
```

Exit 0. All nine gates on the sealed `filesystem.squashfs` passed
(`build-gates.log`):

- `check-special-modes`: OK (27 required paths, 20 setuid/setgid)
- `check-package-manifest`: OK (2032 packages)
- `check-image-hygiene`: OK
- `check-desktop-entries`: OK (172 entries)
- `check-fast-startup`: OK
- `check-recovery-mode`: OK
- `check-crash-ui`: OK
- `check-restart-options`: OK
- `check-boot-guard`: OK

Source-mode gates also passed: `scripts/check-restart-options.sh` and
`scripts/check-crash-ui.sh` (`check-restart-options-source.log`,
`check-crash-ui-source.log`).

ISO and size cost:

- New release ISO: **2,113,929,216 bytes**; reference ISO:
  **2,113,929,216 bytes** -> **0 bytes** ISO size change (same cylinder
  alignment).
- Embedded `filesystem.squashfs`: reference 1,698,791,424 bytes -> new
  1,698,799,616 bytes -> **+8,192 bytes** compressed.
- New raw files in the image: 62,427 bytes (theme folder, greeter runner,
  PAM helper, PAM service) plus 4,256 bytes in the rebuilt kernel crash
  renderer and the userspace crash screen script changes.
- No new packages (0 bytes installed package cost).

## QEMU verification

Harness: fresh Calamares install from the new ISO with
`scripts/smoke-calamares-btrfs.sh -m 1536 --stage install` (passed, see
`calamares-install.log`), then the installed disk booted with the repo's QMP
and serial helpers (`scripts/calamares-qmp.py`, `scripts/serial-run.py`) at
1280x800 under KVM. The test added a temporary passwordless admin rule on the
guest only to read state over the serial console after each reboot.

### Login screen

- The login screen shows the **Restart options** button beside Sleep, Restart,
  Shut Down and Other... (`login-01-button.png`). Pressing it opens the page
  with all four choices (`login-02-options.png`).
- Choosing a level opens the `kdialog` password prompt for the selected user
  (`login-03-password-prompt.png`, `login-04-kernel-prompt.png`).
- A wrong password shows `Authentication failed for celestial. The password was
  wrong or the account cannot log in.` on the page, and neither SDDM nor the
  boot ID changes (`login-05-wrong-password.png`).
- **Restart SDDM**: sddm PID 1239 -> 5187, greeter restarted, boot ID
  unchanged `cc00736e-...`, SDDM active.
- **Restart userspace (Soft Reboot Low)**: boot ID unchanged
  `0402df58-...`, kernel uptime grew 58 s -> 145 s, sddm PID 1201 -> 3050,
  login screen returned.
- **Restart kernel (Soft Reboot High)**: boot ID changed
  `0402df58-...` -> `613d530b-...`, new kernel instance booted, command line
  has no `BOOT_IMAGE=`, SDDM active.
- **Full restart**: boot ID changed `cc00736e-...` -> `0402df58-...`, SDDM
  active.
- **Normal password login**: typing `celestial` on the normal login screen
  started the Plasma X11 session (`plasmashell`, `kwin_x11`, `seat0` session,
  screenshot `login-06-plasma-login.png`; the screenshot was taken during the
  Plasma splash, the serial check confirms the processes).
- Evidence logs: `qemu-logs/after-sddm.log`, `after-userspace.log`,
  `after-kernel.log`, `after-full.log`, `normal-login.log`, `pre-wrong.log`,
  `post-wrong.log`.

### Userspace crash screen

- Started `celestial-crash-screen@manual.service` on the installed system; the
  screen showed `UNIT_FAILED` with the new **O Restart options** button
  (`crash-01-main.png`).
- Pressing **O** with the QEMU keyboard opened the three-choice options page
  (`crash-02-options.png`).
- Pressing **Enter** on **Restart userspace** ran the helper directly: boot ID
  stayed `613d530b-...`, uptime grew 49 s -> 226 s, the crash-screen service
  ended and SDDM came back active (`qemu-logs/crash-after-userspace.log`).

### Kernel panic crash screen

- Triggered a real panic (`echo c > /proc/sysrq-trigger`) on the installed
  system. The kexec crash kernel showed the Celestial panic screen with
  countdown 22 s, the stop code `CELESTIAL_SYSRQ_TRIGGERED_CRASH`, `Space: details - O: restart options -
  Enter: restart now` (`panic-01-main.png`).
- Pressing **O** opened the kernel crash screen options page with **Full
  restart (normal boot)**, **Power off**, the note that userspace/kernel
  restart need the running system, and the countdown still running (21 s)
  (`panic-02-options.png`).
- Leaving the page alone let the countdown expire: the machine rebooted
  normally (boot ID `aa169f84-...` -> `67583a0f-...`), the panic log was saved
  under `/var/log/celestial-crash/` each time, and SDDM came back active
  (`qemu-logs/post-panic2.log`).

## What could not be proven in QEMU / still open

- **Real hardware kexec and Secure Boot/kernel lockdown** are not tested (QEMU
  KVM has no Secure Boot or lockdown). The helper reports a refused kexec load
  and restarts nothing; the login-screen and userspace-crash options use the
  same helper as the desktop menu.
- **Wayland session login**: the installed default switched to Plasma Wayland
  later (see `doc/wayland/README.md`). This original run verified the normal
  password login on Plasma X11; the extra Restart options button is in the
  shared theme, so it is present on both sessions.
- **Kernel panic crash screen**: the **Power off** choice was not selected in
  QEMU (it powers the VM off) and the crash screen does not offer userspace or
  kexec levels by design (documented above). Its options page and the countdown
  default to a normal reboot were verified.
- **Userspace crash screen**: only the **Restart userspace** choice was run in
  QEMU; **Restart kernel** and **Full restart** use the same helper calls that
  were verified end to end from the login screen and the desktop menu.
- **Login screen non-admin account**: the helper checks group membership
  before PAM, but a non-admin account was not exercised separately in QEMU;
  the wrong-password rejection was.

## Files in this directory

- `login-*.png`, `crash-*.png`, `panic-*.png` - QEMU screenshots.
- `build-gates.log`, `calamares-install.log`, `check-*.log` - build and gate
  outputs.
- `qemu-logs/` - serial evidence logs from the installed guest.
