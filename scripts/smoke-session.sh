#!/bin/bash
# Live-session load test: open the heavier desktop applications, then sample
# memory, window count and plasmashell every 5 s for two minutes.
#
# Every sample is POSTed as it is taken, so the last one survives even if the
# session freezes - which is what the zram work (item 6) was measured with.
PATH=/usr/sbin:/sbin:$PATH
export PATH
HOST=${SMOKE_HOST:-http://10.0.2.2:8099}
SAMPLES=${SMOKE_SAMPLES:-24}
R=/tmp/smoke-session.txt
HB=/tmp/smoke-session-hb.txt
export DISPLAY=${DISPLAY:-:0}
: >"$R"
: >"$HB"
exec >>"$R" 2>&1
post() { curl -s --max-time 20 -X POST --data-binary @"$1" "$HOST/up/$2" >/dev/null 2>&1; }
trap 'post "$R" smoke-session.txt' EXIT
hb() { echo "$(date +%H:%M:%S) $*" >>"$HB"; post "$HB" smoke-session-hb.txt; }

echo "===== MEMORY BASELINE ====="
free -m
awk '/MemTotal|MemAvailable|SwapTotal|SwapFree|Dirty|Writeback:/{print "  " $0}' /proc/meminfo
echo "swap devices: $(tail -n +2 /proc/swaps 2>/dev/null | tr '\n' ' ')"
echo "zram: $(ls /dev/zram* 2>/dev/null | tr '\n' ' ')"
echo "user: $(id)"

hb baseline "$(free -m | awk '/Mem:/{print "used="$3"MB avail="$7"MB"}')"

echo "===== OPENING LOAD ====="
setsid firefox-esr "$HOST/" >/tmp/load-ff.log 2>&1 &
setsid thunderbird >/tmp/load-tb.log 2>&1 &
setsid gnome-software >/tmp/load-gs.log 2>&1 &
setsid vlc --no-video /usr/share/sounds/freedesktop/stereo/bell.oga >/tmp/load-vlc.log 2>&1 &
setsid mpv --no-video --force-window=yes --loop-file=inf /usr/share/sounds/freedesktop/stereo/bell.oga >/tmp/load-mpv.log 2>&1 &
for i in 1 2 3; do setsid konsole >"/tmp/load-k$i.log" 2>&1 & done
sleep 10
echo "windows after launch: $(wmctrl -l 2>/dev/null | wc -l)"

echo "===== SAMPLING ====="
for i in $(seq 1 "$SAMPLES"); do
	avail=$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo)
	used=$(free -m | awk '/Mem:/{print $3}')
	wins=$(wmctrl -l 2>/dev/null | wc -l)
	shell=$(pgrep -c -x plasmashell)
	hb "t=$((i * 5))s used=${used}MB avail=${avail}MB windows=${wins} plasmashell=${shell}"
	sleep 5
done

echo "===== AFTER LOAD ====="
free -m
echo "windows:"; wmctrl -l 2>/dev/null | sed 's/^/  /'
echo "user errors:"; timeout 15 journalctl --user -p 3 --no-pager 2>&1 | tail -12 | sed 's/^/  /'
timeout 15 import -window root -silent /tmp/s5-final.png 2>/dev/null && post /tmp/s5-final.png s5-final.png
