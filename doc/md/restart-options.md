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
- **SDDM login screen**: the Breeze theme ships fixed action buttons in its
  package QML. Celestial only overrides `theme.conf`, so adding the menu to the
  login screen is not a simple configuration change and was skipped. Another
  screen can call the command or helper as described above.

## See also

- Build and verification notes: `doc/restart-options/README.md`
- [Fast Startup](fast-startup.md)
