#!/bin/bash
# Fast tests for the Wayland desktop switch: SDDM greeter and installed
# default session, no XWayland, native-Wayland Celestial helpers and the
# Wayland-aware test scripts. No root, display or ISO needed.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TREE=$REPO/config/includes.chroot
T=$(mktemp -d /var/tmp/test-wayland.XXXXXX)
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok: $*"; }
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

have() { # have FILE NEEDLE
	if [ -f "$1" ] && grep -Fq -- "$2" "$1"; then
		ok "$3"
	else
		bad "$3"
	fi
}

# ---- SDDM: Wayland greeter and installed Wayland default -------------------
SDDM=$TREE/etc/sddm.conf.d/10-celestial.conf
have "$SDDM" 'DisplayServer=wayland' \
	"SDDM runs the greeter on Wayland"
have "$SDDM" 'GreeterEnvironment=QT_WAYLAND_SHELL_INTEGRATION=layer-shell' \
	"the Wayland greeter uses layer-shell"
have "$SDDM" 'CompositorCommand=kwin_wayland --drm --no-lockscreen --no-global-shortcuts --locale1' \
	"the Wayland greeter uses installed KWin, not weston"
have "$SDDM" 'Current=celestial' "the Celestial login theme stays selected"
have "$SDDM" 'HaltCommand=/usr/local/bin/celestial-fast-startup greeter-shutdown' \
	"the greeter Shut Down stays Fast Startup"
have "$SDDM" 'RebootCommand=/usr/bin/systemctl reboot' \
	"the greeter Reboot stays a real reboot"
if grep -q 'CompositorCommand=.*weston' "$SDDM"; then
	bad "the Wayland greeter still asks for weston, which is not installed"
else
	ok "the Wayland greeter needs no new compositor package"
fi
# Installed default session is Plasma Wayland.
STATE=$TREE/var/lib/sddm/state.conf
have "$STATE" 'Session=/usr/share/wayland-sessions/plasma.desktop' \
	"SDDM preselects Plasma Wayland on the installed system"
if grep -RqsE '^\[Autologin\]' "$SDDM"; then
	if sed -n '/^\[Autologin\]/,/^\[/p' "$SDDM" |
		grep -qx 'Session=plasma.desktop'; then
		ok "Autologin Session defaults to Plasma Wayland"
	else
		bad "Autologin Session does not default to Plasma Wayland"
	fi
fi
# Plasma's session files exist in the image base (installed build) and both
# Wayland and X11 remain selectable.
KIT=$REPO/config/package-lists/desktop-kde.list.chroot
for pkg in plasma-desktop plasma-workspace kwin-wayland kwin-x11 qt6-wayland \
	layer-shell-qt; do
	if grep -qx "$pkg" "$KIT" || grep -q "^$pkg\$" "$KIT"; then
		ok "package list names $pkg"
	else
		bad "package list does not name $pkg"
	fi
done
# The live medium keeps its documented X11 safety override.
LIVE=$TREE/etc/systemd/system/celestial-default-session.service
have "$LIVE" 'Session=plasmax11' \
	"the live medium still forces Plasma X11"
# The installed desktop does not use XWayland: KWin starts without --xwayland.
DROPIN=$TREE/etc/systemd/user/plasma-kwin_wayland.service.d/10-celestial-no-xwayland.conf
if [ -f "$DROPIN" ]; then
	ok "the KWin user service drop-in exists"
	if grep -qx 'ExecStart=' "$DROPIN" &&
		grep -qx 'ExecStart=/usr/bin/kwin_wayland_wrapper' "$DROPIN"; then
		ok "the KWin user service starts without --xwayland"
	else
		bad "the KWin user service drop-in does not clear --xwayland"
	fi
else
	bad "the KWin user service drop-in is missing"
fi
have "$TREE/etc/xdg/kwinrc" 'ButtonsOnRight=IAX' \
	"KWin titlebar still has minimize, maximize and close buttons"
# X11-only Plasma helpers are skipped cleanly when there is no DISPLAY.
for unit in plasma-ksmserver plasma-kaccess plasma-xembedsniproxy \
	plasma-gmenudbusmenuproxy; do
	DROPIN=$TREE/etc/systemd/user/$unit.service.d/10-celestial-no-xwayland.conf
	if [ -f "$DROPIN" ] && grep -qx 'ConditionEnvironment=DISPLAY' "$DROPIN"; then
		ok "$unit is skipped without an X display"
	else
		bad "$unit has no no-X-display condition"
	fi
done
# The splash screen picks the Wayland Qt platform when WAYLAND_DISPLAY is set.
KSPLASH=$TREE/usr/local/bin/celestial-ksplash
if [ -x "$KSPLASH" ] && grep -q 'QT_QPA_PLATFORM=wayland' "$KSPLASH" &&
	grep -qx 'ExecStart=/usr/local/bin/celestial-ksplash' \
		"$TREE/etc/systemd/user/plasma-ksplash.service.d/10-celestial-wayland.conf"; then
	ok "Plasma splash screen uses Wayland on a Wayland session"
else
	bad "Plasma splash screen still forces the xcb platform"
fi
SPLASH=$TREE/usr/share/plasma/look-and-feel/org.kde.oxygen/contents/splash/Splash.qml
if [ -f "$SPLASH" ] && ! grep -q 'bottomRect' "$SPLASH"; then
	ok "Oxygen splash screen no longer references undefined bottomRect"
else
	bad "Oxygen splash screen still has the bottomRect ReferenceError"
fi
if grep -q 'rm -f /etc/debian_chroot' \
	"$TREE/etc/calamares/scripts/celestial-target-setup.sh"; then
	ok "installed system removes the live-build debian_chroot marker"
else
	bad "installed system keeps the (live) prompt marker"
fi
if grep -q 'rm -f /etc/apt/sources.list' \
	"$TREE/etc/calamares/scripts/celestial-target-setup.sh"; then
	ok "installed system removes the duplicate apt sources.list"
else
	bad "installed system keeps the duplicate apt sources.list"
fi

# ---- Round 2: display recovery, disk-full screen, lock screen, services ----
BUMBLE=$TREE/etc/systemd/system/bumblebeed.service.d/10-celestial-nvidia-only.conf
have "$BUMBLE" 'ExecCondition=' \
	"bumblebeed runs only with an Nvidia PCI device"
have "$BUMBLE" '0x10de' \
	"the bumblebeed condition checks the Nvidia vendor ID"
GUARD=$TREE/usr/local/sbin/celestial-display-guard
if [ -x "$GUARD" ] && python3 -c 'import py_compile,sys; py_compile.compile(sys.argv[1], doraise=True)' \
	"$GUARD" 2>/dev/null; then
	ok "the display guard exists, is executable and parses"
else
	bad "the display guard is missing or does not parse"
fi
have "$GUARD" 'restarting sddm' \
	"the display guard restarts SDDM for a dead greeter or session"
have "$GUARD" 'kwin_wayland' "the display guard watches KWin"
have "$TREE/etc/systemd/system/celestial-display-guard.service" \
	'ExecStart=/usr/local/sbin/celestial-display-guard' \
	"the display guard unit starts the guard"
if [ "$(readlink "$TREE/etc/systemd/system/multi-user.target.wants/celestial-display-guard.service")" = \
	'/etc/systemd/system/celestial-display-guard.service' ]; then
	ok "the display guard is enabled at boot"
else
	bad "the display guard is not enabled at boot"
fi
have "$TREE/etc/systemd/system/celestial-disk-full-screen.service" \
	'Conflicts=sddm.service' \
	"the disk-full screen replaces SDDM instead of fighting it"
have "$TREE/etc/systemd/system/celestial-disk-full-screen.service" \
	'--stop-code DISK_FULL' "the disk-full screen uses stop code DISK_FULL"
have "$GUARD" 'celestial-disk-full-screen.service' \
	"the guard shows the disk-full screen when the disk is full"
LOCKUI=$TREE/usr/share/plasma/shells/org.kde.plasma.desktop/contents/lockscreen/LockScreenUi.qml
have "$LOCKUI" 'uiVisible = true' \
	"the lock screen shows the password box without a click"
have "$LOCKUI" 'id: lockErrorMessage' \
	"the lock screen error has its own readable label"
have "$LOCKUI" 'Text.Outline' "the lock screen error text has an outline"
have "$TREE/usr/lib/x86_64-linux-gnu/qt6/qml/org/kde/breeze/components/SessionManagementScreen.qml" \
	'notificationsLabel' "the Breeze lock screen error label is styled too"

# ---- Celestial apps and helpers under Wayland ------------------------------
HUB=$TREE/usr/local/bin/celestial-hub
if grep -nE 'xdotool|wmctrl|xrandr|xset|xinput|xclip|xcalib|numlockx|DISPLAY|XAUTHORITY' "$HUB" >/dev/null; then
	bad "Celestial Hub still depends on an X11 tool or DISPLAY"
else
	ok "Celestial Hub uses GTK3 native Wayland (no X11 tool)"
fi
if grep -q 'Gtk.Window' "$HUB"; then
	ok "Celestial Hub keeps a normal GTK window with KWin titlebar buttons"
else
	bad "Celestial Hub window is missing"
fi

CRASH=$TREE/usr/local/bin/celestial-crash-screen
have "$CRASH" 'os.environ.get("WAYLAND_DISPLAY")' \
	"the crash screen uses its GTK path on Wayland"
if grep -q 'xinit\|xdpyinfo\|xdotool' "$CRASH"; then
	bad "the crash screen calls an X-only tool"
else
	ok "the crash screen calls no X-only tool"
fi
CRASHSTART=$TREE/usr/local/libexec/celestial-crash-screen-start
have "$CRASHSTART" '/dev/fb0' \
	"the crash screen wrapper keeps the framebuffer path (no X needed)"
have "$CRASHSTART" 'xinit' \
	"the crash screen wrapper keeps its real-X fallback outside Plasma"

REC=$TREE/usr/local/bin/celestial-recovery
have "$REC" "if os.environ.get('DISPLAY') and not os.environ.get('WAYLAND_DISPLAY'):" \
	"recovery runs xset only on its own X server, not on Wayland"
have "$REC" "if os.environ.get('WAYLAND_DISPLAY'):" \
	"recovery fullscreens its update window on Wayland"

# The two launchers that run a GUI as root pass the Wayland socket, and keep
# the old X authority path for an X11 live session.
for f in celestial-install celestial-update; do
	path=$TREE/usr/local/bin/$f
	have "$path" 'WAYLAND_DISPLAY' "$f passes WAYLAND_DISPLAY to root"
	have "$path" 'XDG_RUNTIME_DIR' "$f passes XDG_RUNTIME_DIR to root"
	if sh -n "$path" 2>/dev/null; then
		ok "$f parses"
	else
		bad "$f has a syntax error"
	fi
done
have "$TREE/usr/local/bin/celestial-install" 'QT_QPA_PLATFORM=wayland' \
	"Calamares is started on Wayland when the desktop is Wayland"
have "$TREE/usr/local/bin/celestial-update" 'GDK_BACKEND=wayland' \
	"the ISO update screen is started on Wayland"

# Fast Startup logs a Plasma Wayland session out through org.kde.Shutdown and
# is allowed to keep the Wayland greeter session alive.
FAST=$TREE/usr/local/bin/celestial-fast-startup
have "$FAST" 'org.kde.Shutdown.logout' \
	"Fast Startup logs Plasma out through its D-Bus service (works on Wayland)"
have "$FAST" 'ensure_greeter' \
	"Fast Startup keeps the SDDM greeter alive on logout"
have "$FAST" 'greeter_session' \
	"Fast Startup detects the SDDM greeter session before and after resume"

# Restart options uses kdialog (native Wayland) and the Plasma user service.
RO=$TREE/usr/bin/celestial-restart-options
have "$RO" 'WAYLAND_DISPLAY' "Restart options recognises a Wayland display"
have "$RO" 'systemctl --user restart plasma-plasmashell.service' \
	"Restart Plasma uses the systemd user service on Wayland"

# Boot log and halt screen are VT/Plymouth, independent of X/Wayland.
PLOG=$TREE/usr/local/sbin/celestial-plymouth-log
have "$PLOG" 'plymouth update --status="@chalt"' \
	"the halt screen uses Plymouth, not X"
have "$PLOG" 'Ctrl+Alt+Delete' \
	"the halt screen keeps the Ctrl+Alt+Delete restart path"

# --x11 option remains a manual fallback for the crash screen only.
have "$CRASH" '"--x11"' "the crash screen keeps its explicit X11 fallback option"

# ---- scripts and docs do not assume X11 ------------------------------------
for f in scripts/smoke-session.sh scripts/verify-admin.sh scripts/verify-removals.sh; do
	path=$REPO/$f
	if grep -Fq '[ -n "${WAYLAND_DISPLAY:-}" ] || export DISPLAY' "$path"; then
		ok "$f does not force DISPLAY on Wayland"
	else
		bad "$f still forces DISPLAY on Wayland"
	fi
done
have "$REPO/scripts/smoke-session.sh" 'window_count()' \
	"smoke-session handles the missing wmctrl window list on Wayland"
have "$REPO/README.md" 'Wayland session by default' \
	"README still documents Wayland as the default"
have "$REPO/doc/showcase/discord-post.md" 'Wayland session by default' \
	"showcase doc no longer calls X11 the default"
if grep -rnEi 'Plasma X11.{0,20}by default|default is Plasma X11|Plasma X11 is the (installed )?default|X11 session by default' \
	"$REPO/README.md" "$REPO/doc" --include='*.md' \
	--exclude-dir=qemu-logs --exclude-dir='*-verification' >/dev/null 2>&1; then
	bad "a doc still says Plasma X11 is the installed default"
else
	ok "docs do not call Plasma X11 the installed default"
fi

# New Wayland configuration files must reach an installed system through the
# ISO update allow list.
python3 - "$REPO" <<'PY'
import importlib.machinery
import importlib.util
import os
import sys

repo = sys.argv[1]
loader = importlib.machinery.SourceFileLoader(
    "iso_update",
    os.path.join(repo, "config/includes.chroot/usr/local/sbin/celestial-iso-update"))
spec = importlib.util.spec_from_loader("iso_update", loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)
paths = [
    "etc/sddm.conf.d/10-celestial.conf",
    "etc/systemd/user/plasma-kwin_wayland.service.d/10-celestial-no-xwayland.conf",
    "etc/systemd/user/plasma-ksmserver.service.d/10-celestial-no-xwayland.conf",
    "etc/systemd/user/plasma-kaccess.service.d/10-celestial-no-xwayland.conf",
    "etc/systemd/user/plasma-xembedsniproxy.service.d/10-celestial-no-xwayland.conf",
    "etc/systemd/user/plasma-gmenudbusmenuproxy.service.d/10-celestial-no-xwayland.conf",
    "etc/systemd/user/plasma-ksplash.service.d/10-celestial-wayland.conf",
    "usr/local/bin/celestial-ksplash",
    "usr/share/plasma/look-and-feel/org.kde.oxygen/contents/splash/Splash.qml",
    "etc/xdg/kwinrc",
    "var/lib/sddm/state.conf",
    "usr/local/bin/celestial-hub",
    "usr/local/bin/celestial-recovery",
    "usr/local/bin/celestial-crash-screen",
    "usr/local/bin/celestial-update",
    "usr/local/bin/celestial-fast-startup",
    "usr/bin/celestial-restart-options",
    "usr/local/sbin/celestial-display-guard",
    "etc/systemd/system/celestial-display-guard.service",
    "etc/systemd/system/celestial-disk-full-screen.service",
    "etc/systemd/system/bumblebeed.service.d/10-celestial-nvidia-only.conf",
    "usr/share/plasma/shells/org.kde.plasma.desktop/contents/lockscreen/LockScreenUi.qml",
    "usr/lib/x86_64-linux-gnu/qt6/qml/org/kde/breeze/components/SessionManagementScreen.qml",
]
for rel in paths:
    assert not mod.denied(rel), "ISO update denies " + rel
print("ok: ISO update delivers %d Wayland files" % len(paths))
PY

if [ "$fails" -eq 0 ]; then
	echo "test-wayland: all checks passed"
	exit 0
fi
echo "test-wayland: $fails failure(s)" >&2
exit 1
