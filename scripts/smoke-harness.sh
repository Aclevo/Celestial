#!/bin/bash
# Boot a Celestial live ISO in QEMU and run the live-session checks against it.
#
#   scripts/smoke-harness.sh [-m RAM_MB] [-p PORT] [-o OUTDIR] [-k] ISO
#
# The ISO is booted headless from its own kernel and initrd with a serial
# console. The harness logs in as the live user, fetches each guest script from
# scripts/smoke-serve.py and runs it; the guest posts its report back to the
# same server, so evidence is kept even if the session hangs. Two scenarios run
# by default:
#
#   verify-admin.sh   setuid modes, passwordless sudo, document portal
#   smoke-session.sh  open the heavy apps, sample memory for two minutes
#
# Exit status 0 when every expectation passes, 1 otherwise. -k keeps the working
# directory (reports, screenshots, QEMU log, console transcript).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
MEM=${SMOKE_MEM:-2048}
PORT=${SMOKE_PORT:-8099}
KEEP=${SMOKE_KEEP:-0}
BOOT_TIMEOUT=${SMOKE_BOOT_TIMEOUT:-900}
OUTDIR=

usage() {
	sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//' >&2
	exit 1
}

while getopts ":m:p:o:t:kh" opt; do
	case $opt in
		m) MEM=$OPTARG ;;
		p) PORT=$OPTARG ;;
		o) OUTDIR=$OPTARG ;;
		t) BOOT_TIMEOUT=$OPTARG ;;
		k) KEEP=1 ;;
		*) usage ;;
	esac
done
shift $((OPTIND - 1))
[ $# -eq 1 ] || usage
case $1 in
	/*) ISO=$1 ;;
	*) ISO=$(pwd)/$1 ;;
esac
[ -f "$ISO" ] || { echo "smoke: no such ISO: $ISO" >&2; exit 1; }

QEMU=${QEMU:-}
BIOS_ARGS=()
QEMU_DIR=${QEMU_DIR:-$HOME/.local/share/celestial/qemu}
if [ -z "$QEMU" ]; then
	# A locally built QEMU, as used when the host has none installed. It needs
	# its own SeaBIOS, which is not on the default search path.
	LOCAL_QEMU="$QEMU_DIR/usr/bin/qemu-system-x86_64"
	if [ -x "$LOCAL_QEMU" ]; then
		QEMU=$LOCAL_QEMU
		LD_LIBRARY_PATH="$QEMU_DIR/usr/lib:$QEMU_DIR/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
		export LD_LIBRARY_PATH
		BIOS_ARGS=(-L "$QEMU_DIR/seabios" -bios "$QEMU_DIR/seabios/bios-256k.bin")
	else
		QEMU=$(command -v qemu-system-x86_64 || true)
	fi
fi
[ -n "$QEMU" ] && [ -x "$QEMU" ] || { echo "smoke: qemu-system-x86_64 not found; set QEMU=" >&2; exit 1; }
command -v python3 >/dev/null || { echo "smoke: python3 is required" >&2; exit 1; }
command -v bsdtar >/dev/null || { echo "smoke: bsdtar is required to unpack the ISO" >&2; exit 1; }
command -v curl >/dev/null || { echo "smoke: curl is required" >&2; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/celestial-smoke.XXXXXX")
mkdir -p "$WORK/boot" "$WORK/http/root" "$WORK/http/inbox"
QEMU_PID= SERVER_PID=

cleanup() {
	[ -n "$QEMU_PID" ] && kill "$QEMU_PID" 2>/dev/null
	[ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
	wait 2>/dev/null
	if [ "$KEEP" = 1 ]; then
		echo "smoke: working directory kept: $WORK"
	else
		rm -rf "$WORK"
	fi
}
trap cleanup EXIT INT TERM

say() { printf 'smoke: %s\n' "$*"; }

# ---- unpack the ISO's kernel and initrd -------------------------------------
say "ISO $ISO ($(stat -c %s "$ISO") bytes)"
bsdtar -xf "$ISO" -C "$WORK/boot" live/vmlinuz live/initrd.img ||
	{ echo "smoke: cannot unpack live/vmlinuz and live/initrd.img from $ISO" >&2; exit 1; }

# ---- serve the guest scripts ------------------------------------------------
cp "$HERE/verify-admin.sh" "$HERE/verify-removals.sh" "$HERE/smoke-session.sh" "$WORK/http/root/"
printf '<!doctype html><meta charset="utf-8"><title>Celestial smoke</title>\n<h1>CELESTIAL SMOKE OK</h1>\n' \
	>"$WORK/http/root/index.html"
python3 "$HERE/smoke-serve.py" --root "$WORK/http/root" --inbox "$WORK/http/inbox" \
	--port "$PORT" >"$WORK/server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 40); do
	curl -sf -o /dev/null "http://127.0.0.1:$PORT/index.html" && break
	sleep 0.25
done
curl -sf -o /dev/null "http://127.0.0.1:$PORT/index.html" ||
	{ echo "smoke: the file server did not start on port $PORT" >&2; exit 1; }

# ---- boot the live system ---------------------------------------------------
ACCEL="-enable-kvm -cpu host"
if [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then
	ACCEL="-accel tcg"
	say "warning: no usable /dev/kvm, falling back to software emulation (very slow)"
fi
say "booting $MEM MB with $QEMU"
# $ACCEL deliberately splits into two arguments
# shellcheck disable=SC2086
"$QEMU" -name celestial-smoke -m "$MEM" -smp 2 $ACCEL \
	${BIOS_ARGS[@]+"${BIOS_ARGS[@]}"} \
	-vga std -global VGA.vgamem_mb=64 -no-reboot -display none \
	-cdrom "$ISO" -kernel "$WORK/boot/live/vmlinuz" -initrd "$WORK/boot/live/initrd.img" \
	-append "boot=live config console=ttyS0,115200 systemd.unit=graphical.target" \
	-nic user,model=e1000 -device qemu-xhci,id=xhci -device usb-tablet,bus=xhci.0 \
	-serial "unix:$WORK/serial.sock,server=on,wait=off" \
	>"$WORK/qemu.log" 2>&1 &
QEMU_PID=$!
for _ in $(seq 1 60); do
	kill -0 "$QEMU_PID" 2>/dev/null || {
		echo "smoke: QEMU exited during startup" >&2
		sed 's/^/  /' "$WORK/qemu.log" >&2
		exit 1
	}
	[ -S "$WORK/serial.sock" ] && break
	sleep 0.5
done

# ---- drive the session ------------------------------------------------------
CONSOLE_RC=0
python3 "$HERE/smoke-console.py" --sock "$WORK/serial.sock" \
	--user user --pass live --boot-timeout "$BOOT_TIMEOUT" \
	--step "curl -s -f http://10.0.2.2:$PORT/verify-removals.sh | bash" \
	"@$WORK/http/inbox/verify-removals.txt" 1200 \
	--step "curl -s -f http://10.0.2.2:$PORT/verify-admin.sh | bash" \
	"@$WORK/http/inbox/verify-admin.txt" 1200 \
	--step "curl -s -f http://10.0.2.2:$PORT/smoke-session.sh | bash" \
	"@$WORK/http/inbox/smoke-session.txt" 1200 \
	2>&1 | tee "$WORK/console.log" || CONSOLE_RC=$?

# ---- collect and judge the reports -----------------------------------------
for f in verify-removals.txt verify-admin.txt smoke-session.txt smoke-session-hb.txt; do
	for _ in $(seq 1 60); do
		[ -s "$WORK/http/inbox/$f" ] && break
		sleep 1
	done
done
if [ -n "$OUTDIR" ]; then
	mkdir -p "$OUTDIR" && cp -a "$WORK/http/inbox/." "$OUTDIR/"
fi

fails=0
check() { # check LABEL FILE ERE
	if [ -f "$2" ] && grep -Eq "$3" "$2"; then
		printf 'PASS  %-42s %s\n' "$1" "$(grep -Em1 "$3" "$2" | sed 's/^ *//')"
	else
		printf 'FAIL  %-42s (%s)\n' "$1" "$(basename "$2"): no match for /$3/"
		fails=$((fails + 1))
	fi
}
check_absent() { # check_absent LABEL FILE ERE
	if [ -f "$2" ] && grep -Eq "$3" "$2"; then
		printf 'FAIL  %-42s %s\n' "$1" "$(grep -Em1 "$3" "$2" | sed 's/^ *//')"
		fails=$((fails + 1))
	else
		printf 'PASS  %-42s no match for /%s/\n' "$1" "$3"
	fi
}

R=$WORK/http/inbox/verify-removals.txt
V=$WORK/http/inbox/verify-admin.txt
S=$WORK/http/inbox/smoke-session.txt
H=$WORK/http/inbox/smoke-session-hb.txt

echo
echo "=== verify-removals.sh ==="
check "AMD graphics firmware present"      "$R" '^OK   amdgpu firmware: [1-9][0-9]* files'
check "Atheros wifi firmware present"      "$R" '^OK   ath10k firmware: [1-9][0-9]* files'
check "no Java runtime in the image"       "$R" '^OK   no java on PATH$'
check "no Java package in dpkg"            "$R" '^OK   no Java package in dpkg$'
check "no Thunderbird binary"              "$R" '^OK   no thunderbird on PATH$'
check "no Thunderbird launcher"            "$R" '^OK   no Thunderbird launcher$'
check "no French locale directory"         "$R" '^OK   no /usr/share/locale/fr$'
check "locales are English only"           "$R" '^OK   no /usr/share/locale directory outside English$'
check "English is still generated"         "$R" '^OK   en_US\.UTF-8 is still generated$'
check "apt-get update works"               "$R" '^OK   apt-get update finished'
check "apt can still plan an install"      "$R" '^OK   apt can still plan an install'
check "the removals script found no fault" "$R" '^failures=0$'

echo
echo "=== verify-admin.sh ==="
check "setuid/setgid modes present"        "$V" '^special-mode count: [1-9][0-9]*$'
check "sudo runs without a password"       "$V" 'uid=0\(root\)'
check "fusermount3 usable"                 "$V" 'fusermount3 version:'
check "document portal active"             "$V" 'xdg-document-portal: active'
check "document portal mounted"            "$V" 'doc mount: .*fuse\.portal'
check "graphical session reached"          "$V" '^plasmashell: [1-9][0-9]* process'

echo
echo "=== smoke-session.sh ==="
check "load test completed all samples"    "$H" ' t=120s '
check_absent "plasma never died"           "$H" 'plasmashell=0'
min_avail=$(sed -n 's/.*avail=\([0-9]\+\)MB.*/\1/p' "$H" 2>/dev/null | sort -n | head -1)
if [ -n "$min_avail" ] && [ "$min_avail" -ge 64 ]; then
	printf 'PASS  %-42s min MemAvailable %s MB\n' "memory stayed available" "$min_avail"
else
	printf 'FAIL  %-42s min MemAvailable %s MB\n' "memory stayed available" "${min_avail:-unknown}"
	fails=$((fails + 1))
fi

echo
echo "=== reports ==="
for f in "$R" "$V" "$S"; do
	echo "--- $(basename "$f")"
	if [ -f "$f" ]; then sed 's/^/  /' "$f"; else echo "  (missing)"; fi
done
echo "--- session samples"
[ -f "$H" ] && sed 's/^/  /' "$H" || echo "  (missing)"

echo
if [ "$CONSOLE_RC" != 0 ]; then
	echo "smoke: the console driver failed (exit $CONSOLE_RC)" >&2
	fails=$((fails + 1))
fi
if [ "$fails" = 0 ]; then
	echo "smoke: OK ($(basename "$ISO"), $MEM MB, all checks passed)"
	exit 0
fi
echo "smoke: FAILED ($fails check(s))"
exit 1
