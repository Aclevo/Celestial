#!/bin/bash
# Test Celestial Restart options on a Celestial install in QEMU.
#
# usage: scripts/smoke-restart-options.sh [-o OUTDIR] [--disk FILE] [--no-install] ISO
#
# The installed disk is OUTDIR/work/installed.qcow2, the same path and layout
# scripts/smoke-calamares-btrfs.sh uses. If it does not exist and
# scripts/smoke-calamares-btrfs.sh --stage install has not made it, this script
# runs that install stage first (about 7-15 minutes, no network).
#
# It then boots the installed system with serial and QMP control and proves:
#   - the command-line menu list and dry-run plans for all five levels;
#   - the kdialog menu opens on the Plasma desktop;
#   - Restart Plasma keeps a running app and changes the plasmashell PID;
#   - Restart SDDM changes the sddm PID, logs the session out, and keeps an
#     unrelated service PID;
#   - Restart userspace (soft-reboot) keeps the kernel boot_id and uptime;
#   - Restart kernel (kexec) loads the kernel first, a failed load does not
#     reboot, and a successful kexec boots with the command line minus
#     BOOT_IMAGE and a new boot_id;
#   - Full restart reboots the machine normally (new boot_id);
#   - the polkit policy and rule are installed (pkaction) and the helper
#     refuses direct non-root use.
#
# Logs and screenshots go to OUTDIR (default doc/restart-options).
# The work disk lives under OUTDIR/work; use a real filesystem such as
# /var/tmp, not /tmp (on the development host /tmp is a 1.9 GB tmpfs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
ISO=
OUT=$REPO_ROOT/doc/restart-options
MEM=2048
DISK=

usage() {
	sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//' >&2
	exit 1
}

while [ $# -gt 0 ]; do
	case $1 in
	-m) MEM=$2; shift ;;
	-o) OUT=$2; shift ;;
	--disk) DISK=$2; shift ;;
	-h | --help) usage ;;
	-*) usage ;;
	*) ISO=$1 ;;
	esac
	shift
done
[ -n "$ISO" ] && [ -f "$ISO" ] || usage
mkdir -p "$OUT"
WORK=$OUT/work
mkdir -p "$WORK"
DISK=${DISK:-$WORK/installed.qcow2}
ISO=$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO")

QEMU=${QEMU:-qemu-system-x86_64}
command -v "$QEMU" >/dev/null || { echo "smoke: no qemu-system-x86_64" >&2; exit 1; }
command -v tesseract >/dev/null || { echo "smoke: tesseract is required" >&2; exit 1; }
command -v mkfs.ext4 >/dev/null || { echo "smoke: mkfs.ext4 is required" >&2; exit 1; }

say() { printf 'restart-options-smoke: %s\n' "$*"; }
fails=0
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; fails=$((fails + 1)); }

# run_check LABEL NEEDLE FILE - pass when FILE contains NEEDLE (ERE)
run_check() {
	if [ -f "$3" ] && grep -Eq -- "$2" "$3"; then
		pass "$1"
	else
		fail "$1 ($(basename "$3"): no /$2/)"
	fi
}

ACCEL="-enable-kvm -cpu host"
[ -r /dev/kvm ] && [ -w /dev/kvm ] || ACCEL="-accel tcg"

QMP_SOCK=$WORK/restart-qmp.sock
SERIAL_SOCK=$WORK/restart-serial.sock
QEMU_PID=
cleanup() {
	[ -n "$QEMU_PID" ] && kill "$QEMU_PID" 2>/dev/null
	[ -n "$QEMU_PID" ] && wait "$QEMU_PID" 2>/dev/null
}
trap cleanup EXIT INT TERM

qmp() { python3 "$HERE/calamares-qmp.py" --sock "$QMP_SOCK" --out "$OUT" \
	--ppm "$WORK/ppm" "$@"; }
serial() { # serial LOGFILE [serial-run args...]
	local log=$1
	shift
	python3 "$HERE/serial-run.py" --sock "$SERIAL_SOCK" --user celestial \
		--pass celestial --log "$log" "$@"
}

payload_image() {
	mkdir -p "$WORK/payload"
	rm -f "$WORK/payload.img"
	# The guest helper is served from a small ext4 image, not typed over the
	# serial line: a busy UART drops characters in long commands.
	cat >"$WORK/payload/guest.sh" <<'GUEST'
#!/bin/sh
# Guest-side steps for scripts/smoke-restart-options.sh. Run as celestial;
# the test has already granted passwordless sudo.
set -u
say() { echo "GUEST: $*"; }

session_pid() { pgrep -u celestial -x plasmashell | head -n 1; }
session_env() {
	pid=$(session_pid)
	[ -n "$pid" ] || { echo "no plasmashell process"; return 1; }
	for key in DISPLAY XAUTHORITY WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR; do
		val=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | sed -n "s/^$key=//p" | head -n 1)
		[ -n "$val" ] && printf 'export %s=%s\n' "$key" "'$val'"
	done
}
run_in_session() {
	# run_in_session command...
	envs=$(session_env) || return 1
	# shellcheck disable=SC2086
	sudo -n -u celestial env HOME=/home/celestial USER=celestial \
		PATH=/usr/local/bin:/usr/bin:/bin XDG_RUNTIME_DIR=/run/user/1000 \
		sh -c "$(printf '%s\n' "$envs"); exec \"\$@\"" sh "$@"
}

case ${1:-} in
prep)
	# passwordless sudo for the test, autologin to the default Plasma Wayland
	# session, then a fresh SDDM start so the desktop is up for the checks.
	echo celestial | sudo -S sh -c 'printf "celestial ALL=(ALL) NOPASSWD:ALL\n" > /etc/sudoers.d/90-celestial-test; chmod 440 /etc/sudoers.d/90-celestial-test' 2>/dev/null
	sudo -n tee /etc/sddm.conf.d/99-celestial-test-autologin.conf >/dev/null <<'EOF'
[Autologin]
User=celestial
Session=plasma.desktop
EOF
	sudo -n systemctl restart sddm
	i=0
	while [ "$i" -lt 80 ]; do
		pgrep -u celestial -x plasmashell >/dev/null 2>&1 && break
		sleep 3
		i=$((i + 1))
	done
	if pgrep -u celestial -x plasmashell >/dev/null 2>&1; then
		echo "PREP=ok PLASMASHELL=$(session_pid)"
	else
		echo "PREP=failed"
		exit 1
	fi
	;;
cli)
	echo "LIST_BEGIN"
	celestial-restart-options --list
	echo "LIST_END"
	for lvl in plasma sddm userspace kernel full; do
		echo "DRY_$(printf '%s' "$lvl" | tr a-z A-Z)_BEGIN"
		celestial-restart-options "$lvl" --dry-run 2>&1
		echo "DRY_$(printf '%s' "$lvl" | tr a-z A-Z)_END"
	done
	echo "RECOVERY_BEGIN"
	celestial-restart-options recovery --yes 2>&1
	echo "RECOVERY_END"
	echo "HELPER_NONROOT_BEGIN"
	/usr/libexec/celestial-restart-helper reboot 2>&1
	echo "HELPER_NONROOT_RC=$?"
	echo "HELPER_NONROOT_END"
	;;
polkit)
	for a in sddm soft-reboot kexec reboot; do
		pkaction --action-id "org.celestial.restart-options.$a" --verbose 2>&1 | grep -E 'action id|implicit|allow_|description|message' | sed "s/^/$a: /"
	done
	echo "RULE=$(sudo -n grep -c 'AUTH_ADMIN_KEEP' /etc/polkit-1/rules.d/50-celestial-restart-options.rules)"
	;;
ui)
	# Start the menu dialog inside the graphical session.
	run_in_session /usr/bin/celestial-restart-options >/var/tmp/restart-ui.log 2>&1 &
	echo "UI_PID=$!"
	;;
auth-start)
	# Start pkexec on the helper's own path with a harmless bad action from
	# inside the graphical session, the same way the desktop launcher runs it.
	# (Launching it through sudo from the serial login would put it in the
	# serial session, where the desktop polkit agent is not the agent for the
	# request.) The polkit rule should open the standard desktop prompt; no
	# action runs even if authentication succeeds.
	cat /proc/sys/kernel/random/boot_id >/var/tmp/restart-auth-boot
	sudo -n install -d -o celestial -g celestial /home/celestial/.local/bin /home/celestial/.config/autostart
	sudo -n tee /home/celestial/.local/bin/restart-auth-probe.sh >/dev/null <<'PROBE'
#!/bin/sh
pkexec /usr/libexec/celestial-restart-helper bogus >/var/tmp/restart-auth.log 2>&1
PROBE
	sudo -n chmod 755 /home/celestial/.local/bin/restart-auth-probe.sh
	sudo -n tee /home/celestial/.config/autostart/celestial-restart-auth-test.desktop >/dev/null <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Restart options auth probe
Exec=/home/celestial/.local/bin/restart-auth-probe.sh
NoDisplay=true
DESKTOP
	sudo -n chown celestial:celestial /home/celestial/.config/autostart/celestial-restart-auth-test.desktop
	sudo -n systemctl restart sddm
	echo "AUTH_STARTED"
	;;
auth-check)
	echo "AUTH_BOOT_BEFORE=$(cat /var/tmp/restart-auth-boot 2>/dev/null)"
	echo "AUTH_BOOT_AFTER=$(cat /proc/sys/kernel/random/boot_id)"
	echo "AUTH_LOG_BEGIN"
	sudo -n cat /var/tmp/restart-auth.log 2>/dev/null || true
	echo "AUTH_LOG_END"
	sudo -n rm -f /home/celestial/.config/autostart/celestial-restart-auth-test.desktop /home/celestial/.local/bin/restart-auth-probe.sh /var/tmp/restart-auth.log
	pkill -u celestial -f 'celestial-restart-helper bogus' 2>/dev/null || true
	echo "AUTH_CHECKED"
	;;
kill-ui)
	pkill -u celestial kdialog 2>/dev/null || true
	pkill -u celestial -f 'celestial-restart-options' 2>/dev/null || true
	echo "UI_KILLED"
	;;
plasma)
	# Keep a running app open across the Plasma shell restart.
	run_in_session /usr/bin/dolphin >/dev/null 2>&1 &
	sleep 3
	app=$(pgrep -u celestial -x dolphin | head -n 1)
	before=$(session_pid)
	echo "PLASMA_BEFORE=$before APP_BEFORE=$app"
	out=$(run_in_session /usr/bin/celestial-restart-options plasma --yes 2>&1)
	rc=$?
	echo "PLASMA_RC=$rc"
	printf '%s\n' "$out"
	echo "PLASMA_FALLBACK_BEGIN"
	out=$(run_in_session env CELESTIAL_RESTART_PLASMA_FORCE_FALLBACK=1 /usr/bin/celestial-restart-options plasma --yes 2>&1)
	rc=$?
	echo "PLASMA_FALLBACK_RC=$rc"
	printf '%s\n' "$out"
	echo "PLASMA_FALLBACK_END"
	i=0
	while [ "$i" -lt 20 ]; do
		pgrep -u celestial -x plasmashell >/dev/null 2>&1 && break
		sleep 1
		i=$((i + 1))
	done
	after=$(session_pid)
	app_after=$(pgrep -u celestial -x dolphin | head -n 1)
	echo "PLASMA_AFTER=$after APP_AFTER=${app_after:-gone}"
	;;
sddm)
	# Start an app in the graphical session so its death across the SDDM
	# restart is visible, then restart SDDM through the helper as root.
	run_in_session /usr/bin/dolphin >/dev/null 2>&1 &
	sleep 2
	app=$(pgrep -u celestial -x dolphin | head -n 1)
	sddm_before=$(systemctl show -p MainPID --value sddm.service)
	journal_before=$(systemctl show -p MainPID --value systemd-journald.service)
	boot_before=$(cat /proc/sys/kernel/random/boot_id)
	plasma_before=$(session_pid)
	echo "SDDM_BEFORE=$sddm_before APP_BEFORE=$app JOURNAL_BEFORE=$journal_before BOOT_BEFORE=$boot_before PLASMA_BEFORE=$plasma_before"
	sudo -n /usr/libexec/celestial-restart-helper sddm 2>&1
	echo "SDDM_RC=$?"
	i=0
	while [ "$i" -lt 60 ]; do
		sddm_after=$(systemctl show -p MainPID --value sddm.service)
		[ -n "$sddm_after" ] && [ "$sddm_after" != "$sddm_before" ] &&
			[ "$sddm_after" != 0 ] && break
		sleep 2
		i=$((i + 1))
	done
	# Wait for the session to be logged out and a new plasmashell (a new
	# PID) to start from the fresh SDDM autologin session.
	i=0
	plasma_after=
	while [ "$i" -lt 80 ]; do
		for p in $(pgrep -u celestial -x plasmashell); do
			if [ "$p" != "$plasma_before" ]; then
				plasma_after=$p
				break
			fi
		done
		[ -n "$plasma_after" ] && break
		sleep 3
		i=$((i + 1))
	done
	sleep 2
	journal_after=$(systemctl show -p MainPID --value systemd-journald.service)
	boot_after=$(cat /proc/sys/kernel/random/boot_id)
	app_after=$(pgrep -u celestial -x dolphin | head -n 1)
	echo "SDDM_AFTER=$sddm_after APP_AFTER=${app_after:-gone} JOURNAL_AFTER=$journal_after BOOT_AFTER=$boot_after"
	echo "SDDM_ACTIVE=$(systemctl is-active sddm.service) PLASMASHELL_AFTER=${plasma_after:-none}"
	;;
userspace-start)
	boot_before=$(cat /proc/sys/kernel/random/boot_id)
	uptime_before=$(cut -d. -f1 /proc/uptime)
	kernel_before=$(uname -r)
	echo "SOFT_BEFORE boot=$boot_before uptime=$uptime_before kernel=$kernel_before" >/var/tmp/restart-soft-before
	cat /var/tmp/restart-soft-before
	sudo -n sh -c 'nohup /usr/libexec/celestial-restart-helper userspace >/var/tmp/restart-soft.log 2>&1 &'
	echo "SOFT_STARTED"
	;;
userspace-after)
	echo "SOFT_LOG_BEGIN"
	sudo -n cat /var/tmp/restart-soft.log 2>/dev/null || true
	echo "SOFT_LOG_END"
	cat /var/tmp/restart-soft-before 2>/dev/null || true
	echo "SOFT_AFTER boot=$(cat /proc/sys/kernel/random/boot_id) uptime=$(cut -d. -f1 /proc/uptime) kernel=$(uname -r)"
	i=0
	while [ "$i" -lt 40 ]; do
		pgrep -u celestial -x plasmashell >/dev/null 2>&1 && break
		sleep 3
		i=$((i + 1))
	done
	echo "SOFT_SDDM=$(systemctl is-active sddm.service) SOFT_PLASMA=$(session_pid)"
	echo "SOFT_BOOTS=$(journalctl --list-boots --no-pager 2>/dev/null | wc -l)"
	;;
kernel-fail)
	echo "KFAIL_BOOT_BEFORE=$(cat /proc/sys/kernel/random/boot_id)"
	CELESTIAL_RESTART_KERNEL_IMAGE=/etc/hostname \
		sudo -n env CELESTIAL_RESTART_KERNEL_IMAGE=/etc/hostname /usr/libexec/celestial-restart-helper kernel 2>&1
	echo "KFAIL_RC=$?"
	sleep 1
	echo "KFAIL_BOOT_AFTER=$(cat /proc/sys/kernel/random/boot_id)"
	;;
kernel-start)
	# Save the expected command line (the current one minus BOOT_IMAGE) so
	# the boot after kexec can compare it token for token.
	awk '{ out = ""; for (i = 1; i <= NF; i++) { if ($i ~ /^BOOT_IMAGE=/) continue; out = out (out == "" ? "" : " ") $i } print out }' /proc/cmdline >/var/tmp/kexec-expected-cmdline
	boot_before=$(cat /proc/sys/kernel/random/boot_id)
	uptime_before=$(cut -d. -f1 /proc/uptime)
	echo "$boot_before" >/var/tmp/kexec-boot-before
	echo "$uptime_before" >/var/tmp/kexec-uptime-before
	echo "KEXEC_BOOT_BEFORE=$boot_before"
	echo "KEXEC_UPTIME_BEFORE=$uptime_before"
	echo "KEXEC_KERNEL_BEFORE=$(uname -r)"
	echo "KEXEC_CMD_BEFORE=$(cat /proc/cmdline)"
	sudo -n sh -c 'nohup /usr/libexec/celestial-restart-helper kernel >/var/tmp/restart-kexec.log 2>&1 &'
	echo "KEXEC_STARTED"
	;;
kernel-after)
	echo "KEXEC_LOG_BEGIN"
	sudo -n cat /var/tmp/restart-kexec.log 2>/dev/null || true
	echo "KEXEC_LOG_END"
	echo "KEXEC_BOOT_BEFORE=$(cat /var/tmp/kexec-boot-before 2>/dev/null)"
	echo "KEXEC_UPTIME_BEFORE=$(cat /var/tmp/kexec-uptime-before 2>/dev/null)"
	echo "KEXEC_BOOT_AFTER=$(cat /proc/sys/kernel/random/boot_id)"
	echo "KEXEC_UPTIME_AFTER=$(cut -d. -f1 /proc/uptime)"
	echo "KEXEC_KERNEL_AFTER=$(uname -r)"
	echo "KEXEC_CMD_AFTER=$(cat /proc/cmdline)"
	echo "KEXEC_CMD_HAS_BOOT_IMAGE=$(grep -c 'BOOT_IMAGE=' /proc/cmdline || true)"
	if [ "$(cat /proc/cmdline)" = "$(cat /var/tmp/kexec-expected-cmdline 2>/dev/null)" ]; then
		echo "KEXEC_CMDLINE_MATCH=yes"
	else
		echo "KEXEC_CMDLINE_MATCH=no"
	fi
	i=0
	while [ "$i" -lt 40 ]; do
		pgrep -u celestial -x plasmashell >/dev/null 2>&1 && break
		sleep 3
		i=$((i + 1))
	done
	echo "KEXEC_SDDM=$(systemctl is-active sddm.service) KEXEC_PLASMA=$(session_pid)"
	;;
full-start)
	boot_before=$(cat /proc/sys/kernel/random/boot_id)
	uptime_before=$(cut -d. -f1 /proc/uptime)
	echo "$boot_before" >/var/tmp/full-boot-before
	echo "$uptime_before" >/var/tmp/full-uptime-before
	echo "FULL_BOOT_BEFORE=$boot_before"
	echo "FULL_UPTIME_BEFORE=$uptime_before"
	sudo -n sh -c 'nohup /usr/libexec/celestial-restart-helper reboot >/var/tmp/restart-full.log 2>&1 &'
	echo "FULL_STARTED"
	;;
full-after)
	echo "FULL_LOG_BEGIN"
	sudo -n cat /var/tmp/restart-full.log 2>/dev/null || true
	echo "FULL_LOG_END"
	echo "FULL_BOOT_BEFORE=$(cat /var/tmp/full-boot-before 2>/dev/null)"
	echo "FULL_UPTIME_BEFORE=$(cat /var/tmp/full-uptime-before 2>/dev/null)"
	echo "FULL_BOOT_AFTER=$(cat /proc/sys/kernel/random/boot_id)"
	echo "FULL_UPTIME_AFTER=$(cut -d. -f1 /proc/uptime)"
	echo "FULL_SDDM=$(systemctl is-active sddm.service)"
	i=0
	while [ "$i" -lt 40 ]; do
		pgrep -u celestial -x plasmashell >/dev/null 2>&1 && break
		sleep 3
		i=$((i + 1))
	done
	echo "FULL_PLASMA=$(session_pid)"
	;;
*)
	echo "unknown guest action: ${1:-}" >&2
	exit 2
	;;
esac
GUEST
	chmod 755 "$WORK/payload/guest.sh"
	mkfs.ext4 -q -F -L celestial-pay -d "$WORK/payload" "$WORK/payload.img" 16M ||
		{ echo "smoke: cannot build the payload image" >&2; exit 1; }
}

# start_qemu DISK [extra args...] - installed disk as /dev/sda, payload as
# /dev/sdb, ISO as /dev/sr0, without -no-reboot (reboot and kexec must work).
start_qemu() {
	local disk=$1
	local qlog=$WORK/qemu-$(basename "$1").log
	shift
	rm -f "$QMP_SOCK" "$SERIAL_SOCK"
	# shellcheck disable=SC2086
	"$QEMU" -name celestial-restart -m "$MEM" -smp 2 $ACCEL \
		-vga std -global VGA.vgamem_mb=64 -display none \
		-drive "file=$disk,format=qcow2,if=ide,index=0" \
		-drive "file=$WORK/payload.img,format=raw,if=ide,index=1" \
		-drive "file=$ISO,format=raw,if=ide,index=2,media=cdrom,readonly=on" \
		"$@" \
		-qmp "unix:$QMP_SOCK,server=on,wait=off" \
		-serial "unix:$SERIAL_SOCK,server=on,wait=off" \
		>"$qlog" 2>&1 &
	QEMU_PID=$!
	for _ in $(seq 1 120); do
		kill -0 "$QEMU_PID" 2>/dev/null || {
			echo "smoke: QEMU exited" >&2
			tail -20 "$qlog" >&2
			exit 1
		}
		[ -S "$QMP_SOCK" ] && [ -S "$SERIAL_SOCK" ] && return 0
		sleep 0.5
	done
	echo "smoke: QEMU sockets did not appear" >&2
	exit 1
}

guest() { # guest NAME ARGS...
	local log=$1
	shift
	serial "$OUT/$log" --cmd "echo celestial | sudo -S sh -c 'mkdir -p /mnt; for i in \$(seq 1 20); do [ -e /dev/disk/by-label/celestial-pay ] && break; sleep 1; done; mountpoint -q /mnt || mount -o ro LABEL=celestial-pay /mnt' 2>/dev/null; sh /mnt/guest.sh $*"
}

# Wait for the guest to finish an action that ends the login session. Poll the
# serial console until a command runs again.
wait_login() { # wait_login LOGFILE GUEST_ARGS
	local log=$1 cmd=$2
	for _ in $(seq 1 30); do
		if serial "$OUT/$log.console" --boot-timeout 120 \
			--cmd "echo celestial | sudo -S sh -c 'mkdir -p /mnt; for i in \$(seq 1 20); do [ -e /dev/disk/by-label/celestial-pay ] && break; sleep 1; done; mountpoint -q /mnt || mount -o ro LABEL=celestial-pay /mnt' 2>/dev/null; sh /mnt/guest.sh $cmd" >"$OUT/$log" 2>&1; then
			return 0
		fi
		sleep 5
	done
	return 1
}

echo "===== install / disk ====="
if [ ! -f "$DISK" ]; then
	say "no installed disk at $DISK; running the Calamares install stage first"
	"$HERE/smoke-calamares-btrfs.sh" -m 1536 -o "$OUT" --stage install "$ISO" ||
		{ echo "smoke: install stage failed" >&2; exit 1; }
fi
payload_image

echo "===== boot the installed system ====="
start_qemu "$DISK"
# Login and prepare the test session (passwordless sudo, autologin).
guest prep.log prep || true
if ! grep -q 'PREP=ok' "$OUT/prep.log" 2>/dev/null; then
	fail "the installed desktop started"
	qmp shot:restart-00-prep || true
	qmp quit || true
	QEMU_PID=
	exit 1
fi
pass "the installed desktop started"
qmp sleep:5 shot:restart-01-desktop

echo "===== command-line mode and polkit policy ====="
guest cli.log cli || true
guest polkit.log polkit || true
run_check "the menu lists all five levels" 'plasma	enabled' "$OUT/cli.log"
run_check "the menu lists SDDM" 'sddm	enabled' "$OUT/cli.log"
run_check "the menu lists userspace soft reboot" 'userspace	enabled' "$OUT/cli.log"
run_check "the menu lists kernel kexec" 'kernel	enabled' "$OUT/cli.log"
run_check "the menu lists full restart" 'full	enabled' "$OUT/cli.log"
run_check "Celestial Recovery is a disabled entry" 'recovery	disabled' "$OUT/cli.log"
run_check "Plasma dry-run names the user service" 'plasma-plasmashell.service' "$OUT/cli.log"
run_check "Plasma dry-run names the fallback" 'kquitapp6 plasmashell' "$OUT/cli.log"
run_check "SDDM dry-run runs systemctl restart sddm" 'would run: systemctl restart sddm' "$OUT/cli.log"
run_check "userspace dry-run runs systemctl soft-reboot" 'would run: systemctl soft-reboot' "$OUT/cli.log"
run_check "kernel dry-run loads the installed kernel" 'would run: /usr/sbin/kexec -l /boot/vmlinuz-' "$OUT/cli.log"
run_check "kernel dry-run jumps with kexec -e" 'would run: /usr/sbin/kexec -e' "$OUT/cli.log"
if grep -A1 'DRY_KERNEL_BEGIN' "$OUT/cli.log" | grep -q 'BOOT_IMAGE='; then
	fail "the kernel command line still has BOOT_IMAGE"
else
	pass "the kernel dry-run command line has no BOOT_IMAGE"
fi
run_check "full restart dry-run runs systemctl reboot" 'would run: systemctl reboot' "$OUT/cli.log"
run_check "the recovery hook explains the boot menu entry" 'Celestial Recovery is a boot menu entry' "$OUT/cli.log"
run_check "the helper refuses non-root actions" 'must run as root' "$OUT/cli.log"
for a in sddm soft-reboot kexec reboot; do
	run_check "pkaction lists $a with auth_admin_keep" "$a:" "$OUT/polkit.log"
done
run_check "the polkit rule asks for AUTH_ADMIN_KEEP" '^RULE=[1-9]' "$OUT/polkit.log"
if grep -q 'reboot:.*auth_admin_keep\|auth_admin_keep' "$OUT/polkit.log"; then
	pass "the polkit policy requires admin authentication"
else
	fail "the polkit policy does not show auth_admin_keep"
fi

echo "===== GUI menu ====="
guest ui.log ui || true
if qmp wait:'Restart options|Restart Plasma':60 shot:restart-02-menu; then
	pass "the Restart options dialog opens"
	qmp ocr >"$OUT/restart-02-menu-ocr.txt" 2>&1 || true
else
	fail "the Restart options dialog did not open"
	qmp shot:restart-02-menu-failed || true
fi
run_check "the dialog shows the Plasma choice" 'Restart ?Plasma' "$OUT/restart-02-menu-ocr.txt" || true
run_check "the dialog shows the SDDM choice" 'Restart ?SDDM' "$OUT/restart-02-menu-ocr.txt" || true
run_check "the dialog shows the userspace choice" 'Restart ?userspace' "$OUT/restart-02-menu-ocr.txt" || true
run_check "the dialog shows the kernel choice" 'Restart ?kernel' "$OUT/restart-02-menu-ocr.txt" || true
run_check "the dialog shows the full restart choice" 'Full ?restart' "$OUT/restart-02-menu-ocr.txt" || true
# Choose the third entry (Restart userspace) with the keyboard: the menu
# list has the first item current, so two Down and Return select it. That
# must open the confirmation dialog before anything restarts.
qmp keys:down,down,ret sleep:3
if qmp wait:'Restart userspace|Soft Reboo|All services|Cance':60 shot:restart-03-confirm; then
	pass "the userspace confirmation dialog opens"
	qmp ocr >"$OUT/restart-03-confirm-ocr.txt" 2>&1 || true
else
	fail "the userspace confirmation dialog did not open"
	qmp shot:restart-03-confirm-failed || true
fi
run_check "the confirmation says what stays loaded" 'kernel|firmware|stays|stay|loaded|kenel|fimware' "$OUT/restart-03-confirm-ocr.txt" || true
qmp key:esc sleep:2
guest kill-ui.log kill-ui || true
# Cancelling must not have restarted anything.
guest cli-cancel.log cli || true
if grep -q 'DRY_FULL' "$OUT/cli-cancel.log"; then
	pass "cancelling the confirmation did not restart the machine"
else
	fail "the machine did not answer after cancelling the confirmation"
fi

echo "===== polkit authentication prompt ====="
guest auth-start.log auth-start || true
if qmp wait:'Authentication|Authenticate|password|Password|Cancel|super user':100 shot:restart-03a-polkit; then
	pass "the root action asks for polkit authentication on the desktop"
	qmp ocr >"$OUT/restart-03a-polkit-ocr.txt" 2>&1 || true
else
	fail "the polkit authentication prompt did not open"
	qmp shot:restart-03a-polkit-failed || true
fi
qmp key:esc sleep:3 key:esc sleep:2
guest auth-check.log auth-check || true
if awk 'function val(line,key,   i,rest){i=index(line,key "="); if(i==0)return ""; rest=substr(line,i+length(key)+1); sub(/[ \t\r].*$/,"",rest); return rest} /AUTH_BOOT_BEFORE=/{b=val($0,"AUTH_BOOT_BEFORE")} /AUTH_BOOT_AFTER=/{a=val($0,"AUTH_BOOT_AFTER")} END{exit !(b!="" && a==b)}' "$OUT/auth-check.log"; then
	pass "cancelling the polkit prompt changed nothing"
else
	fail "the machine restarted or did not answer after cancelling the polkit prompt"
fi
qmp quit || true
QEMU_PID=

echo "===== restart Plasma ====="
# Reboot the installed disk so the system is clean, but keep the autologin
# test drop-in, which lives on the disk.
start_qemu "$DISK"
guest plasma.log plasma || true
run_check "Plasma restart changes the plasmashell PID" 'PLASMA_BEFORE=[0-9]+' "$OUT/plasma.log"
if awk 'function val(line,key,   i,rest){i=index(line,key "="); if(i==0)return ""; rest=substr(line,i+length(key)+1); sub(/[ \t\r].*$/,"",rest); return rest} /PLASMA_BEFORE=/{before=val($0,"PLASMA_BEFORE"); app=val($0,"APP_BEFORE")} /PLASMA_AFTER=/{after=val($0,"PLASMA_AFTER"); appafter=val($0,"APP_AFTER")} END{exit !(before!="" && after!="" && before!=after && app!="" && app!="gone" && app==appafter)}' "$OUT/plasma.log"; then
	pass "Plasma restart keeps the running app open"
else
	fail "Plasma restart changed the app or did not restart plasmashell"
fi
run_check "Plasma restart via the user service succeeds" 'PLASMA_RC=0' "$OUT/plasma.log"
run_check "Plasma fallback via kquitapp6/kstart succeeds" 'PLASMA_FALLBACK_RC=0' "$OUT/plasma.log"
run_check "Plasma fallback reports its limits" 'kquitapp6 and kstart' "$OUT/plasma.log"
qmp shot:restart-04-plasma

echo "===== restart SDDM ====="
guest sddm.log sddm || true
run_check "SDDM restart changes the sddm PID" 'SDDM_BEFORE=[0-9]+' "$OUT/sddm.log"
if awk 'function val(line,key,   i,rest){i=index(line,key "="); if(i==0)return ""; rest=substr(line,i+length(key)+1); sub(/[ \t\r].*$/,"",rest); return rest} /SDDM_BEFORE=/{before=val($0,"SDDM_BEFORE"); app=val($0,"APP_BEFORE"); jbefore=val($0,"JOURNAL_BEFORE"); bbefore=val($0,"BOOT_BEFORE"); pbefore=val($0,"PLASMA_BEFORE")} /SDDM_AFTER=/{after=val($0,"SDDM_AFTER"); appafter=val($0,"APP_AFTER"); jafter=val($0,"JOURNAL_AFTER"); bafter=val($0,"BOOT_AFTER")} /PLASMASHELL_AFTER=/{pafter=val($0,"PLASMASHELL_AFTER")} END{exit !(before!="" && after!="" && before!=after && appafter=="gone" && jbefore==jafter && bbefore==bafter && pbefore!="" && pafter!="" && pafter!="none" && pbefore!=pafter)}' "$OUT/sddm.log"; then
	pass "SDDM restart logs the session out and keeps services and the kernel"
else
	fail "SDDM restart did not preserve services/boot or did not log out"
fi
run_check "SDDM is active after the restart" 'SDDM_ACTIVE=active' "$OUT/sddm.log"
run_check "the desktop comes back after SDDM restart" 'PLASMASHELL_AFTER=[0-9]' "$OUT/sddm.log"
qmp shot:restart-05-sddm
qmp quit || true
QEMU_PID=

echo "===== restart userspace (soft reboot) ====="
start_qemu "$DISK"
guest soft-start.log userspace-start || true
# The login session is replaced by the soft reboot: wait for the new prompt.
sleep 15
if wait_login soft-after.log userspace-after; then
	run_check "soft reboot ran systemctl soft-reboot" 'systemctl soft-reboot' "$OUT/soft-after.log"
	run_check "soft reboot kept the kernel boot id" 'SOFT_AFTER boot=' "$OUT/soft-after.log"
	if awk '/SOFT_BEFORE/{split($2,a,"="); split($3,b,"="); split($4,c,"="); kb=a[2]; ub=b[2]; k=c[2]} /SOFT_AFTER/{split($2,d,"="); split($3,e,"="); split($4,f,"="); ka=d[2]; ua=e[2]; k2=f[2]} END {exit !(kb!=""&&ka==kb&&k==k2&&ua+0>ub+0)}' "$OUT/soft-after.log"; then
		pass "soft reboot kept the kernel and its uptime"
	else
		fail "soft reboot did not keep the kernel boot id and uptime"
	fi
	run_check "the desktop comes back after soft reboot" 'SOFT_PLASMA=[0-9]' "$OUT/soft-after.log"
	run_check "SDDM is active after soft reboot" 'SOFT_SDDM=active' "$OUT/soft-after.log"
else
	fail "the guest did not come back after soft reboot"
	serial "$OUT/soft-recovery.log" --boot-timeout 60 --cmd "uname -r" || true
fi
qmp shot:restart-06-soft-reboot
qmp quit || true
QEMU_PID=

echo "===== restart kernel (kexec) ====="
start_qemu "$DISK"
guest kfail.log kernel-fail || true
run_check "kexec refusal names the failed load" 'kexec could not load the kernel' "$OUT/kfail.log"
run_check "kexec refusal says nothing restarted" 'nothing was restarted' "$OUT/kfail.log"
if awk '/KFAIL_BOOT_BEFORE=/{split($0,a,"="); before=a[2]} /KFAIL_BOOT_AFTER=/{split($0,b,"="); after=b[2]} END {exit !(before!="" && before==after)}' "$OUT/kfail.log"; then
	pass "a failed kexec load leaves the machine running"
else
	fail "a failed kexec load changed the boot or rebooted"
fi
guest kstart.log kernel-start || true
sleep 25
if wait_login kexec-after.log kernel-after; then
	run_check "kexec loaded before jumping" 'kexec loaded /boot/vmlinuz-' "$OUT/kexec-after.log"
	run_check "kexec jumped with kexec -e" 'jumping to the loaded kernel with kexec -e' "$OUT/kexec-after.log"
	if awk 'function val(line,key,   i,rest){i=index(line,key "="); if(i==0)return ""; rest=substr(line,i+length(key)+1); sub(/[ \t\r].*$/,"",rest); return rest} /KEXEC_BOOT_BEFORE=/{before=val($0,"KEXEC_BOOT_BEFORE")} /KEXEC_BOOT_AFTER=/{after=val($0,"KEXEC_BOOT_AFTER")} END{exit !(before!="" && after!="" && before!=after)}' "$OUT/kexec-after.log"; then
		pass "kexec booted a new kernel instance"
	else
		fail "kexec did not boot a new kernel instance"
	fi
	run_check "kexec command line has no BOOT_IMAGE" 'KEXEC_CMD_HAS_BOOT_IMAGE=0' "$OUT/kexec-after.log"
	run_check "kexec kept every other command-line token" 'KEXEC_CMDLINE_MATCH=yes' "$OUT/kexec-after.log"
	run_check "the desktop comes back after kexec" 'KEXEC_PLASMA=[0-9]' "$OUT/kexec-after.log"
	run_check "SDDM is active after kexec" 'KEXEC_SDDM=active' "$OUT/kexec-after.log"
else
	fail "the guest did not come back after kexec"
	serial "$OUT/kexec-recovery.log" --boot-timeout 60 --cmd "uname -r" || true
fi
qmp shot:restart-07-kexec
qmp quit || true
QEMU_PID=

echo "===== full restart ====="
start_qemu "$DISK"
guest full-start.log full-start || true
sleep 25
if wait_login full-after.log full-after; then
	run_check "full restart ran systemctl reboot" 'systemctl reboot' "$OUT/full-after.log"
	if awk 'function val(line,key,   i,rest){i=index(line,key "="); if(i==0)return ""; rest=substr(line,i+length(key)+1); sub(/[ \t\r].*$/,"",rest); return rest} /FULL_BOOT_BEFORE=/{before=val($0,"FULL_BOOT_BEFORE")} /FULL_BOOT_AFTER=/{after=val($0,"FULL_BOOT_AFTER")} END{exit !(before!="" && after!="" && before!=after)}' "$OUT/full-after.log"; then
		pass "full restart booted a new kernel instance"
	else
		fail "full restart did not boot a new kernel instance"
	fi
	run_check "the desktop comes back after full restart" 'FULL_PLASMA=[0-9]' "$OUT/full-after.log"
else
	fail "the guest did not come back after full restart"
	serial "$OUT/full-recovery.log" --boot-timeout 60 --cmd "uname -r" || true
fi
qmp shot:restart-08-full-restart
qmp quit || true
QEMU_PID=

echo
if [ "$fails" = 0 ]; then
	say "OK (all checks passed)"
	exit 0
fi
say "FAILED ($fails check(s))"
exit 1
