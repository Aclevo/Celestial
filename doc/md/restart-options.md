# Restart options

Celestial has a **Restart options** menu with five restart levels, from
lightest to deepest. It is in the application menu under **System**,
**Settings** and **Utilities**, and the command is
`/usr/bin/celestial-restart-options`.

| Menu entry | What it runs | What restarts | What stays |
|---|---|---|---|
| **Restart Plasma** | `systemctl --user restart plasma-plasmashell.service`, fallback `kquitapp6 plasmashell` + `kstart plasmashell` | Only the Plasma desktop shell | Running apps stay open. The panel and widgets reload; tray icons can take a few seconds to return. |
| **Restart SDDM** | `systemctl restart sddm` | The login screen (SDDM). The current session logs out and apps close. | Other system services and the kernel stay running. |
| **Restart userspace (Soft Reboot Low)** | `systemctl soft-reboot` | systemd, every service and user space | The kernel, drivers and firmware stay loaded. |
| **Restart kernel (Soft Reboot High)** | `kexec -l` the installed kernel and initrd with the current kernel line minus `BOOT_IMAGE`, then `kexec -e` | The kernel and user space | Firmware (BIOS/UEFI) stays loaded, so the machine skips firmware start-up. |
| **Full restart** | `systemctl reboot` | Everything: apps, services, kernel and firmware | Nothing |

Every entry is listed from lightest to deepest, and the menu text says what
restarts and what stays. The four deeper levels ask for confirmation. A normal
desktop user gets the standard polkit password prompt for the root actions.

**Celestial Recovery** is a boot menu entry in the GRUB boot menu, added by the
recovery work. It is listed as a disabled placeholder in the menu; this menu
does not start the recovery environment.

## Command line and other callers

The same command has a command-line mode, used by tests and easy to call from
the SDDM greeter or the recovery screen:

```bash
celestial-restart-options --list             # menu entries, tab separated
celestial-restart-options plasma --yes
celestial-restart-options sddm --yes
celestial-restart-options userspace --yes
celestial-restart-options kernel --yes
celestial-restart-options full --yes
celestial-restart-options kernel --dry-run   # show the kexec line, change nothing
```

`--yes` skips this menu's own confirmation (use it after your own
confirmation). `--dry-run` changes nothing and needs no administrator
password; it prints the kexec command line as a normal user. When the caller is already root,
the command calls `/usr/libexec/celestial-restart-helper` directly; otherwise
the root levels go through `pkexec`, which shows the polkit prompt.

Another screen can call `/usr/libexec/celestial-restart-helper` directly as
root with one of `sddm`, `userspace`, `kernel` or `reboot`. The helper never
asks a question.

## Restart options on the crash screens

Both crash screens have an **O Restart options** page with the same three rows:
**Restart userspace (Soft Reboot Low)**, **Restart kernel (Soft Reboot High)**
and **Full restart**. Up/Down or 1/2/3 selects a row, Enter runs it, R still
restarts at once, and Esc goes back.

The userspace crash screen (`celestial-crash-screen`) runs as root and calls
`/usr/libexec/celestial-restart-helper` for each row. The kernel panic crash
screen (the SysRq/kexec crash kernel) shows the same rows, but only **Full
restart** is available there: the panic crash initrd has no systemd, no helper
and no `kexec-tools`. Choosing row 1 or row 2 shows `<title> is not available
from the kernel crash screen.` in yellow and changes nothing. The kernel screen
also accepts **P** to power off, shown in its footer; see `doc/crash-screen.md`.

## Kernel restart (Soft Reboot High) details

The helper finds the installed kernel and initrd for `uname -r`:

- `/boot/vmlinuz-$(uname -r)` and `/boot/initrd.img-$(uname -r)`,
- on the live medium: `/run/live/medium/live/vmlinuz` and `initrd.img`.

It takes `/proc/cmdline`, removes only the `BOOT_IMAGE=...` token, and keeps
every other token (`root=`, `rootflags=`, `boot=live`, `console=`, ...). It
runs:

```bash
kexec -l KERNEL --initrd=INITRD --command-line="CMDLINE"
kexec -e
```

If `kexec -l` fails, the helper prints the error, says that nothing was
restarted, and does **not** run `kexec -e`. Kernel lockdown blocks kexec and is
reported before the load. The action needs the `kexec-tools` package, which is
in the image.

## Polkit

The root actions are one helper, `/usr/libexec/celestial-restart-helper`. The
desktop command runs it through `pkexec`. Celestial ships:

- `/usr/share/polkit-1/actions/org.celestial.restart-options.policy` with the
  named actions for SDDM, user space, kexec and reboot, all `auth_admin_keep`
  for an active desktop session;
- `/etc/polkit-1/rules.d/50-celestial-restart-options.rules`, which pins
  `org.freedesktop.policykit.exec` (the action `pkexec` always checks) for this
  helper to `AUTH_ADMIN_KEEP` for every user except root.

The live medium keeps its documented passwordless live user rule; an installed
Celestial system shows the standard polkit password dialog through
`polkit-kde-agent-1`.

## Login screen (SDDM)

The Celestial login screen has a **Restart options** button beside Sleep,
Restart and Shut Down. It works before any user logs in. The button opens a
page with the levels that make sense before login:

| Login-screen choice | What it runs | What restarts | What stays |
|---|---|---|---|
| **Restart userspace (Soft Reboot Low)** | `soft-reboot` helper action | systemd, every service and user space; the login screen returns | The kernel, drivers and firmware |
| **Restart kernel (Soft Reboot High)** | `kernel` helper action | The kernel and user space with kexec | Firmware (BIOS/UEFI) |
| **Restart SDDM** | `sddm` helper action | The login screen only | Other services and the kernel |
| **Full restart** | `reboot` helper action | Everything | Nothing |

The theme is a separate folder, `/usr/share/sddm/themes/celestial`, derived
from the Debian Breeze theme package. Celestial sets `Current=celestial` in
`/etc/sddm.conf.d/10-celestial.conf`; the packaged Breeze files are not edited.

No polkit agent runs before login, so the button uses its own authentication
path:

1. `RestartOptions.qml` runs `/usr/libexec/celestial-greeter-restart ACTION USER`
   through the Plasma5Support executable data source. `USER` is the selected
   account on the login screen.
2. That unprivileged script asks for the administrator password with
   `kdialog --password` and sends it to the root helper on standard input. The
   password is never in the command line or process list.
3. `/usr/libexec/celestial-sddm-auth` is the only file with the setuid bit
   (`4755 root root`, listed in `config/special-modes.list`). It checks that the
   account is in the `sudo` group, verifies the password with PAM
   (`/etc/pam.d/celestial-restart`, `pam_unix.so`), then runs
   `/usr/libexec/celestial-restart-helper ACTION` as root.
4. The helper runs the same action as the desktop menu. It prints any error
   to standard error, which the QML page shows; a wrong password or a failed
   kexec load restarts nothing.

The login screen itself (normal password login, Plasma X11 and Wayland
sessions) is unchanged apart from the extra button. `kdialog` is already in
the image for the desktop Restart options menu; no package was added for the
login screen.

## Crash screens

Both emergency crash screens offer **Restart options** with the keyboard.
They run as root, so they call `/usr/libexec/celestial-restart-helper` directly
and need no polkit prompt.

- **Userspace crash screen** (`celestial-crash-screen`, see
  `doc/crash-ui/README.md`): press **O** on the main or details screen to open
  the options page. It lists **Restart userspace (Soft Reboot Low)**,
  **Restart kernel (Soft Reboot High)** and **Full restart**. Use Up/Down (or
  1/2/3) to select and Enter to run; Esc goes back. R still restarts at once.
- **Kernel panic crash screen** (`doc/crash-screen.md`): press **O** on the main
  or details screen to open its options page. It lists the same three rows as
  the userspace screen: **Restart userspace (Soft Reboot Low)**, **Restart
  kernel (Soft Reboot High)** and **Full restart**. Only **Full restart** runs;
  rows 1 and 2 show `<title> is not available from the kernel crash screen.`
  because the panic crash kernel runs from the small crash initrd (only
  `/init`, `makedumpfile`, libraries and a few modules; no systemd, no restart
  helper and no `kexec-tools`) inside the fixed 128 MB crash reservation. The
  30 s countdown keeps running and still defaults to a normal reboot. **P**
  powers off from this page (kernel screen only; shown in the footer).

## Limits and notes

- **Restart Plasma** restarts the shell, not the window manager or apps. The
  panel and widgets are rebuilt and tray icons can take a few seconds to come
  back. If the systemd user unit is absent or fails, the helper falls back to
  `kquitapp6 plasmashell` followed by `kstart plasmashell`.
- **Restart SDDM** ends the current graphical session, so unsaved work in open
  apps is lost, as with logging out.
- **Restart userspace** needs a systemd version with `soft-reboot` (systemd 253
  or newer; Celestial has 257). It detaches the old root and starts user space
  again on the same kernel.
- **Restart kernel** needs `kexec-tools` and a kernel that allows kexec
  (kernel lockdown off). Secure Boot with kernel lockdown can refuse kexec; the
  error is shown and the running system is kept. kexec is tested in QEMU; real
  hardware may refuse or behave differently for some drivers.
- **SDDM login screen**: the login-screen menu needs an administrator account
  in the `sudo` group; the login screen itself still works for all accounts.
  Kexec from the login screen has the same kernel lockdown/Secure Boot limits
  as the desktop menu. The panic crash screen cannot run the userspace or kexec
  levels; see the crash screens section.

## See also

- Build and verification notes: `doc/restart-options/README.md`
- Login screen and crash screen verification: `doc/login-restart/README.md`
- [Fast Startup](fast-startup.md)
