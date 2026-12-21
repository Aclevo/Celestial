#!/bin/bash
# Verify, from inside a running Celestial live session, that the administrative
# tools work: the setuid/setgid modes survived sealing, sudo and pkexec run
# without a password, and the Flatpak document portal is up.
#
# Served to the guest and run there by scripts/smoke-harness.sh. The report is
# POSTed back to the host server and the session is left at the desktop.
PATH=/usr/sbin:/sbin:$PATH
export PATH
HOST=${SMOKE_HOST:-http://10.0.2.2:8099}
R=/tmp/verify-admin.txt
[ -n "${WAYLAND_DISPLAY:-}" ] || export DISPLAY=${DISPLAY:-:0}
: >"$R"
exec >>"$R" 2>&1
post() { curl -s --max-time 30 -X POST --data-binary @"$1" "$HOST/up/$2" >/dev/null 2>&1; }
trap 'post "$R" verify-admin.txt' EXIT
shot() {
	if [ -n "${WAYLAND_DISPLAY:-}" ] && command -v spectacle >/dev/null 2>&1; then
		spectacle -b -n -o "/tmp/v-$1.png" >/dev/null 2>&1 && post "/tmp/v-$1.png" "v-$1.png"
	elif [ -n "${DISPLAY:-}" ]; then
		import -window root -silent "/tmp/v-$1.png" 2>/dev/null && post "/tmp/v-$1.png" "v-$1.png"
	fi
}

# The harness starts this as soon as the live user logs in; wait for the desktop.
for _ in $(seq 1 60); do
	pgrep -x plasmashell >/dev/null 2>&1 && break
	sleep 5
done

echo "===== MODES IN THE RUNNING SYSTEM ====="
for f in /usr/bin/sudo /usr/bin/pkexec /usr/bin/fusermount3 /usr/bin/passwd /usr/bin/su \
         /usr/bin/crontab /usr/bin/at /usr/lib/polkit-1/polkit-agent-helper-1 \
         /usr/lib/dbus-1.0/dbus-daemon-launch-helper /usr/sbin/unix_chkpwd; do
	stat -c '  %a %U:%G %n' "$f"
done
echo "special-mode count: $(find / -xdev \( -perm -4000 -o -perm -2000 \) -type f 2>/dev/null | wc -l)"

echo "===== PASSWORDLESS POLICY ====="
echo "sudoers.d/live: $(cat /etc/sudoers.d/live 2>&1)"
echo "polkit live rule: $(ls /usr/share/polkit-1/rules.d/ 2>&1 | tr '\n' ' ')"
echo "user groups: $(id)"

echo "===== ADMINISTRATIVE TOOLS ====="
echo "--- sudo -n id"
timeout 20 sudo -n id 2>&1 | sed 's/^/  /'
echo "--- sudo -n systemctl is-system-running"
timeout 20 sudo -n systemctl is-system-running 2>&1 | sed 's/^/  /'
echo "--- pkexec id"
timeout 20 pkexec id </dev/null 2>&1 | sed 's/^/  /'
echo "--- fusermount3 --version"
timeout 10 fusermount3 --version 2>&1 | sed 's/^/  /'
echo "--- crontab -l"
timeout 10 crontab -l 2>&1 | sed 's/^/  /'
echo "--- ping (unprivileged ICMP)"
timeout 10 ping -c 2 -W 2 10.0.2.2 2>&1 | tail -3 | sed 's/^/  /'

echo "===== FLATPAK DOCUMENT PORTAL ====="
echo "xdg-document-portal: $(timeout 10 systemctl --user is-active xdg-document-portal 2>&1) / $(timeout 10 systemctl --user is-enabled xdg-document-portal 2>&1)"
timeout 15 systemctl --user --no-pager status xdg-document-portal 2>&1 | head -14 | sed 's/^/  /'
echo "doc mount: $(findmnt -n /run/user/1000/doc 2>&1)"
echo "mount contents:"; ls -la /run/user/1000/doc 2>&1 | sed 's/^/  /'

echo "===== SESSION ====="
echo "session: ${XDG_SESSION_TYPE:-tty} ${XDG_CURRENT_DESKTOP} (run from a serial login)"
echo "plasmashell: $(pgrep -c -x plasmashell) process(es)"
echo "memory: $(free -m | awk '/Mem:/{print "used="$3"MB avail="$7"MB"}')"
shot admin
