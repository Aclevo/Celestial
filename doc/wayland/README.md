# Celestial on Wayland

Celestial's installed desktop uses Plasma Wayland by default. The login screen
also runs on Wayland, using KWin (already installed for Plasma; no new package).

## Configuration

- `/etc/sddm.conf.d/10-celestial.conf`
  - `DisplayServer=wayland` and
    `GreeterEnvironment=QT_WAYLAND_SHELL_INTEGRATION=layer-shell` make SDDM run
    the Celestial theme on Wayland with KWin.
  - `[Wayland] CompositorCommand=kwin_wayland --drm --no-lockscreen
    --no-global-shortcuts --locale1` replaces SDDM's default `weston` command
    (weston is not installed).
  - `[Autologin] Session=plasma.desktop` selects Plasma Wayland.
- `/var/lib/sddm/state.conf` preselects
  `/usr/share/wayland-sessions/plasma.desktop`. Plasma X11
  (`/usr/share/xsessions/plasmax11.desktop`) stays selectable at login.
- `/etc/systemd/user/plasma-kwin_wayland.service.d/10-celestial-no-xwayland.conf`
  starts KWin without `--xwayland`: no Celestial desktop app needs XWayland.
- The live medium keeps Plasma X11 in
  `celestial-default-session.service` as its documented virtual-machine
  safety fallback.

## Celestial pieces

| Piece | How it runs on Wayland |
|---|---|
| Celestial Hub | GTK3 native Wayland; KWin titlebar buttons stay `ButtonsOnRight=IAX` |
| Crash report window | GTK3 native Wayland |
| Crash screen | Framebuffer on a VT; its GTK fallback supports Wayland and keeps `--x11` for the real-X fallback |
| Recovery UI | Its own `xinit` X server on the recovery boot entry; in desktop update mode it uses native Wayland and skips `xset` |
| Restart options | `kdialog` on Wayland; Restart Plasma uses `systemctl --user restart plasma-plasmashell.service`; root actions go through the helper unchanged |
| Fast Startup | Logs out through `org.kde.Shutdown.logout` and keeps the SDDM greeter |
| Boot log and halt screen | Plymouth/VT keyboard, independent of X/Wayland |

`celestial-install` and `celestial-update` pass `WAYLAND_DISPLAY` and
`XDG_RUNTIME_DIR` to the root GUI process when the session is Wayland, and
keep the X authority path for an X11 session.

## Tests

`tests/test-wayland.sh` checks the configuration, launchers, helpers, scripts
and ISO update allow list. The verification screenshots and logs from the
QEMU run live with the change report (not committed).

## Verified on the test ISO

A fresh Calamares install from the rebuilt test ISO gave:

- SDDM greeter on KWin Wayland (`kwin_wayland` + `sddm-greeter-qt6`, no Xorg
  or Xwayland), with the default session `Plasma (Wayland)`.
- Plasma Wayland desktop with `XDG_SESSION_TYPE=wayland` and no Xwayland or
  Xorg process.
- Celestial Hub native Wayland window: tabs open, maximize titlebar button and
  Alt+F4 close work; a root `kdialog` connects to the user's Wayland socket.
- Fast Startup logs out to the Wayland greeter, hibernates, and resumes with
  the same boot ID and the Wayland greeter shown.
- Halt screen hint and Ctrl+Alt+Delete restart; crash screen "Esc Restart now"
  and Esc restart; recovery UI home and Troubleshoot tiles; halt screen L log.
- Boot screen shows `Starting up · L: boot messages` and L toggles the log.
  On a fast installed boot the log feed can have no rows yet before Plymouth
  quits (about 2 s window in KVM); the shutdown/halt log renders full rows.
