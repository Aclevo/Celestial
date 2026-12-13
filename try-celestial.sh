#!/usr/bin/env bash
# try-celestial.sh - boot the Celestial Linux live ISO in a QEMU virtual machine.
#
# The live system runs entirely from memory: your disks are only read, never
# written. Close the window (or press Ctrl+C in the terminal) to stop it.
#
#   ./try-celestial.sh                  # newest ISO it can find, in a window
#   ./try-celestial.sh path/to.iso      # a specific image
#   ./try-celestial.sh --memory 3072 --cpus 4
#   ./try-celestial.sh --vnc            # no local GUI? view it over VNC
#   ./try-celestial.sh --menu           # use the ISO's boot menu (installer)
#
# Live session: log in as "user" (auto-login) / screen-unlock password: live
set -euo pipefail

PROG=${0##*/}
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

ISO=""
MEMORY=2048
CPUS=2
ACCEL=auto
DISPLAY_MODE=""
VNC=0
MENU=0
EXTRA=()

usage() {
	cat <<EOF
$PROG - boot the Celestial Linux live image in QEMU

Usage: $PROG [ISO] [options] [-- QEMU_ARGS...]

Options:
  -m, --memory MB     guest RAM in MiB (default: 2048)
  -c, --cpus N        virtual CPUs (default: 2)
  -d, --display NAME  QEMU display backend: gtk, sdl, none (default: auto)
      --vnc [N]       serve the screen over VNC on 127.0.0.1:5900 (+N)
      --menu          boot the ISO's own menu instead of the live session
                      directly (needed for the installer; press Enter there)
      --qemu PATH     use a specific qemu-system-x86_64 binary
      --no-kvm        do not use hardware virtualisation (much slower)
      --kvm           require hardware virtualisation
  -h, --help          this text

If no ISO is given, the newest of these is used:
  $ROOT/iso/*.iso, $ROOT/celestial-*.iso, $ROOT/live-image-*.hybrid.iso,
  /var/tmp/celestial-iso/live-image-amd64.hybrid.iso

QEMU is looked up on PATH, then in \$QEMU_BIN, then in
\${XDG_DATA_HOME:-\$HOME/.local/share}/celestial/qemu

The kernel and initrd are unpacked from the ISO into
\${XDG_CACHE_HOME:-\$HOME/.cache}/celestial-try so the live session starts
without waiting at the boot menu.
EOF
}

die() { printf '%s: %s\n' "$PROG" "$*" >&2; exit 1; }
warn() { printf '%s: warning: %s\n' "$PROG" "$*" >&2; }

while [ $# -gt 0 ]; do
	case $1 in
	-h | --help) usage; exit 0 ;;
	-m | --memory) [ $# -ge 2 ] || die "--memory needs a value"; MEMORY=$2; shift 2 ;;
	-c | --cpus) [ $# -ge 2 ] || die "--cpus needs a value"; CPUS=$2; shift 2 ;;
	-d | --display) [ $# -ge 2 ] || die "--display needs a value"; DISPLAY_MODE=$2; shift 2 ;;
	--vnc)
		VNC=1
		if [ $# -ge 2 ] && printf '%s' "$2" | grep -qx '[0-9]\+'; then
			VNC=$2
			shift
		fi
		shift
		;;
	--menu) MENU=1; shift ;;
	--qemu) [ $# -ge 2 ] || die "--qemu needs a value"; QEMU_BIN=$2; shift 2 ;;
	--no-kvm) ACCEL=tcg; shift ;;
	--kvm) ACCEL=kvm; shift ;;
	--) shift; EXTRA=("$@"); break ;;
	-*) die "unknown option: $1 (see --help)" ;;
	*)
		[ -z "$ISO" ] || die "only one ISO can be given (got '$ISO' and '$1')"
		ISO=$1
		shift
		;;
	esac
done

case $MEMORY in '' | *[!0-9]*) die "--memory must be a number of MiB" ;; esac
case $CPUS in '' | *[!0-9]*) die "--cpus must be a number" ;; esac

# ---------------------------------------------------------------- find the ISO
newest() {
	local best="" f
	for f in "$@"; do
		[ -f "$f" ] || continue
		if [ -z "$best" ] || [ "$f" -nt "$best" ]; then best=$f; fi
	done
	printf '%s' "$best"
}

if [ -z "$ISO" ]; then
	ISO=$(newest \
		"$ROOT"/iso/*.iso \
		"$ROOT"/celestial-*.iso \
		"$ROOT"/live-image-*.hybrid.iso \
		/var/tmp/celestial-iso/live-image-amd64.hybrid.iso)
fi
[ -n "$ISO" ] && [ -f "$ISO" ] || die "no Celestial ISO found - build one with 'make build', or pass the path to an ISO"

# An ISO9660 volume descriptor starts at sector 16 (offset 32769).
if [ "$(dd if="$ISO" bs=1 skip=32769 count=5 2>/dev/null)" != "CD001" ]; then
	die "$ISO does not look like an ISO9660 image"
fi

# --------------------------------------------------------------- find QEMU
QEMU_BUNDLE="${XDG_DATA_HOME:-$HOME/.local/share}/celestial/qemu"
if [ -z "${QEMU_BIN:-}" ]; then
	if command -v qemu-system-x86_64 >/dev/null 2>&1; then
		QEMU_BIN=$(command -v qemu-system-x86_64)
	elif [ -x "$QEMU_BUNDLE/usr/bin/qemu-system-x86_64" ]; then
		QEMU_BIN=$QEMU_BUNDLE/usr/bin/qemu-system-x86_64
	fi
fi
if [ -z "${QEMU_BIN:-}" ] || [ ! -x "$QEMU_BIN" ]; then
	printf '%s: qemu-system-x86_64 not found - install QEMU first:\n' "$PROG" >&2
	. /etc/os-release 2>/dev/null || true
	case ${ID:-} in
	arch | cachyos | endeavouros | manjaro | garuda) printf '  sudo pacman -S --needed qemu-desktop\n' >&2 ;;
	debian | ubuntu | linuxmint | pop | kali) printf '  sudo apt install qemu-system-x86\n' >&2 ;;
	fedora | rhel | centos | rocky | almalinux) printf '  sudo dnf install qemu-system-x86\n' >&2 ;;
	opensuse* | suse*) printf '  sudo zypper install qemu-x86\n' >&2 ;;
	*) printf '  install qemu-system-x86 with your package manager\n' >&2 ;;
	esac
	exit 1
fi

# A side-loaded QEMU tree keeps its own libraries next to the binary.
QEMU_DIR=$(cd -- "$(dirname -- "$QEMU_BIN")" && pwd)
if [ "$QEMU_DIR" != "/usr/bin" ] && [ -d "$QEMU_DIR/../lib" ]; then
	LD_LIBRARY_PATH="$QEMU_DIR/../lib:$QEMU_DIR/../lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
	export LD_LIBRARY_PATH
fi
BIOS_ARGS=()
if [ -f "$QEMU_DIR/../../seabios/bios-256k.bin" ]; then
	BIOS="$QEMU_DIR/../../seabios"
	BIOS_ARGS=(-L "$BIOS" -bios "$BIOS/bios-256k.bin")
fi

"$QEMU_BIN" --version >/dev/null 2>&1 || die "$QEMU_BIN does not run (missing libraries?)"

# ------------------------------------------------------------ display backend
BACKENDS=$("$QEMU_BIN" -display help 2>/dev/null || true)
have_backend() { printf '%s\n' "$BACKENDS" | grep -qx "$1"; }

if [ "$VNC" -gt 0 ]; then
	:
elif [ -n "$DISPLAY_MODE" ]; then
	if [ "$DISPLAY_MODE" != none ] && ! have_backend "$DISPLAY_MODE"; then
		die "this QEMU has no '$DISPLAY_MODE' display backend (available: $(printf '%s' "$BACKENDS" | tr '\n' ' '))"
	fi
elif [ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ] && have_backend gtk; then
	DISPLAY_MODE=gtk
elif [ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ] && have_backend sdl; then
	DISPLAY_MODE=sdl
elif have_backend gtk; then
	DISPLAY_MODE=gtk
else
	printf '%s: this QEMU (%s) has no graphical display backend, so it cannot\n' "$PROG" "$QEMU_BIN" >&2
	printf 'open a window. Install a desktop QEMU build, which also runs faster and\n' >&2
	printf 'handles your mouse properly:\n' >&2
	. /etc/os-release 2>/dev/null || true
	case ${ID:-} in
	arch | cachyos | endeavouros | manjaro | garuda) printf '  sudo pacman -S --needed qemu-desktop\n\n' >&2 ;;
	debian | ubuntu | linuxmint | pop | kali) printf '  sudo apt install qemu-system-x86\n\n' >&2 ;;
	fedora | rhel | centos | rocky | almalinux) printf '  sudo dnf install qemu-system-x86\n\n' >&2 ;;
	*) printf '  install qemu-system-x86 with your package manager\n\n' >&2 ;;
	esac
	printf 'Or re-run with --vnc and open 127.0.0.1:5900 in a VNC viewer.\n' >&2
	exit 3
fi

# ------------------------------------------------- kernel/initrd from the ISO
# The ISO's own menu never times out, so the live session is started directly
# from the kernel and initrd that the image carries in /live.
APPEND="boot=live config splash locales=en_US.UTF-8"
KERNEL_ARGS=()
unpack_iso() {
	local tool out
	local cache="${XDG_CACHE_HOME:-$HOME/.cache}/celestial-try"
	local stamp
	stamp=$(printf '%s|%s' "$ISO" "$(stat -c %s "$ISO" 2>/dev/null || echo 0)" | cksum | cut -d' ' -f1)
	out="$cache/$stamp"
	if [ -f "$out/vmlinuz" ] && [ -f "$out/initrd.img" ]; then
		printf '%s' "$out"
		return 0
	fi
	mkdir -p "$out"
	for tool in bsdtar 7z xorriso; do
		command -v "$tool" >/dev/null 2>&1 || continue
		case $tool in
		bsdtar)
			bsdtar -xf "$ISO" -C "$out" live/vmlinuz live/initrd.img isolinux/live.cfg 2>/dev/null || continue
			;;
		7z)
			7z x -y -o"$out" "$ISO" live/vmlinuz live/initrd.img isolinux/live.cfg >/dev/null 2>&1 || continue
			;;
		xorriso)
			(osirrox -indev "$ISO" -extract /live/vmlinuz "$out/vmlinuz" \
				-extract /live/initrd.img "$out/initrd.img" \
				-extract /isolinux/live.cfg "$out/isolinux/live.cfg" >/dev/null 2>&1) || continue
			;;
		esac
		[ -f "$out/live/vmlinuz" ] && mv -f "$out/live/vmlinuz" "$out/vmlinuz"
		[ -f "$out/live/initrd.img" ] && mv -f "$out/live/initrd.img" "$out/initrd.img"
		[ -f "$out/vmlinuz" ] && [ -f "$out/initrd.img" ] || continue
		# reuse the cmdline the ISO's own bootloader would pass
		local cfg
		for cfg in "$out/isolinux/live.cfg" "$out/live.cfg"; do
			[ -f "$cfg" ] || continue
			local line
			line=$(awk '/^[[:space:]]*append[[:space:]]/ {sub(/^[[:space:]]*append[[:space:]]+/, ""); print; exit}' "$cfg")
			[ -n "$line" ] && printf '%s\n' "$line" > "$out/append"
			break
		done
		printf '%s' "$out"
		return 0
	done
	return 1
}

if [ "$MENU" = 0 ]; then
	if LIVE_DIR=$(unpack_iso); then
		KERNEL_ARGS=(-kernel "$LIVE_DIR/vmlinuz" -initrd "$LIVE_DIR/initrd.img")
		[ -s "$LIVE_DIR/append" ] && APPEND=$(cat "$LIVE_DIR/append")
		KERNEL_ARGS+=(-append "$APPEND")
	else
		warn "cannot unpack the live kernel (no bsdtar/7z/xorriso); booting the ISO menu instead - press Enter there"
		MENU=1
	fi
fi

# --------------------------------------------------------------------- machine
KVM=0
if [ "$ACCEL" != tcg ] && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
	KVM=1
elif [ "$ACCEL" = kvm ]; then
	die "/dev/kvm is not usable - start the VM with --no-kvm (very slow) only if you must"
fi

AVAIL_MB=$(awk '/^MemAvailable:/ {printf "%d", $2 / 1024}' /proc/meminfo 2>/dev/null || echo 4096)
if [ "$MEMORY" -gt "$AVAIL_MB" ]; then
	warn "asking for ${MEMORY} MiB of guest RAM but only ${AVAIL_MB} MiB is available; the machine may start swapping"
fi

# virtio-gpu is the card Plasma's compositor handles best; QEMU's "std" VGA
# (bochs) trips kwin_wayland's framebuffer allocation, so give it a larger
# VRAM buffer when it is all that is available.
VGA_ARGS=()
if "$QEMU_BIN" -device help 2>/dev/null | grep -q 'name "virtio-vga"'; then
	VGA_ARGS=(-device virtio-vga)
elif "$QEMU_BIN" -device help 2>/dev/null | grep -q 'name "virtio-gpu-pci"'; then
	VGA_ARGS=(-device virtio-gpu-pci)
else
	VGA_ARGS=(-vga std -global VGA.vgamem_mb=64)
fi

CMD=("$QEMU_BIN"
	-name "Celestial Linux live"
	-m "$MEMORY"
	-smp "$CPUS"
	-cdrom "$ISO"
	-no-reboot)
CMD+=("${VGA_ARGS[@]}")
[ ${#BIOS_ARGS[@]} -eq 0 ] || CMD+=("${BIOS_ARGS[@]}")
CMD+=(-boot d)
if [ "$KVM" = 1 ]; then
	CMD+=(-enable-kvm -cpu host)
else
	CMD+=(-cpu max)
	warn "hardware virtualisation is not available - booting under TCG, this takes several minutes"
fi

if [ "$VNC" -gt 0 ]; then
	CMD+=(-vnc "127.0.0.1:$((VNC - 1))")
elif [ "$DISPLAY_MODE" = none ]; then
	CMD+=(-display none)
else
	CMD+=(-display "$DISPLAY_MODE")
fi

[ ${#KERNEL_ARGS[@]} -eq 0 ] || CMD+=("${KERNEL_ARGS[@]}")
[ ${#EXTRA[@]} -eq 0 ] || CMD+=("${EXTRA[@]}")

# ---------------------------------------------------------------------- run it
printf '\nCelestial Linux live image\n'
printf '  ISO     %s (%s)\n' "$ISO" "$(du -h -- "$ISO" | cut -f1)"
printf '  machine %s MiB RAM, %s vCPU, %s\n' "$MEMORY" "$CPUS" \
	"$([ "$KVM" = 1 ] && echo 'KVM acceleration' || echo 'software emulation')"
[ "$VNC" -gt 0 ] && printf '  screen  VNC 127.0.0.1:%s\n' "$((5900 + VNC - 1))"
printf '  login   user "user", screen-unlock password "live"\n'
printf '  stop    close the window, or Ctrl+C here\n\n'
if [ "$MENU" = 1 ]; then
	printf 'Booting the ISO menu: choose "Live (amd64)" with Enter.\n\n'
else
	printf 'Booting the live session directly - the desktop appears after a minute\nor two, depending on the machine.\n\n'
fi

exec "${CMD[@]}"
