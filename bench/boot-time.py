#!/usr/bin/env python3
"""Boot a Celestial live ISO in QEMU/KVM and time boot start -> Plasma ready.

Uses the Celestial kernel and initrd unpacked from the release ISO, serial
console login as user/live, then reads the start time of the plasmashell
process from /proc (kernel starttime since boot) to get the desktop-ready time
without serial-login delay.
"""
import argparse
import json
import os
import re
import socket
import subprocess
import sys
import time

BASE = '/var/tmp/celestial-bench'
BENCH = '/home/ob/Projects/Celestial-bench/bench'
LOGS = os.path.join(BENCH, 'logs')
VMLINUZ = os.path.join(BASE, 'iso/live/vmlinuz')
INITRD = os.path.join(BASE, 'iso/live/initrd.img')
FAIL_WORDS = (
    'No supported filesystem images found',
    'Can not mount ',
    'Kernel panic',
    'Unknown file system type',
    'not available.',
)

CHUNK = 8
CHUNK_PAUSE = 0.04
LINE_PAUSE = 0.4


class Console:
    def __init__(self, sock_path, log_path):
        self.log = open(log_path, 'w')
        self.buf = ''
        self.sock = None
        deadline = time.time() + 30
        while True:
            try:
                self.sock = socket.socket(socket.AF_UNIX)
                self.sock.settimeout(0.5)
                self.sock.connect(sock_path)
                break
            except OSError:
                if time.time() > deadline:
                    raise RuntimeError('serial socket never appeared')
                time.sleep(0.1)

    def read_until(self, markers, timeout, failure_words=()):
        deadline = time.time() + timeout
        while True:
            for m in markers:
                if m in self.buf:
                    idx = self.buf.index(m) + len(m)
                    out = self.buf[:idx]
                    self.buf = self.buf[idx:]
                    self.log.write(out)
                    self.log.flush()
                    return ('marker', m, out)
            for w in failure_words:
                if w in self.buf:
                    idx = self.buf.index(w) + len(w)
                    out = self.buf[:idx]
                    self.log.write(out)
                    self.log.flush()
                    return ('failure', w, out)
            if time.time() > deadline:
                return ('timeout', None, self.buf)
            try:
                data = self.sock.recv(4096).decode('utf-8', 'replace')
            except socket.timeout:
                data = ''
            if data:
                self.buf += data
                self.log.write(data)
                self.log.flush()

    def send_line(self, line):
        data = line.encode()
        for i in range(0, len(data), CHUNK):
            self.sock.sendall(data[i:i + CHUNK])
            time.sleep(CHUNK_PAUSE)
        self.sock.sendall(b'\n')
        time.sleep(LINE_PAUSE)

    def close(self):
        try:
            if self.log:
                self.log.close()
        except Exception:
            pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--name', required=True)
    ap.add_argument('--iso', required=True)
    ap.add_argument('--timeout', type=int, default=300)
    ap.add_argument('--mem', type=int, default=2048)
    args = ap.parse_args()
    os.makedirs(LOGS, exist_ok=True)
    sock = '/tmp/bench-boot-%s.sock' % args.name
    if os.path.exists(sock):
        os.unlink(sock)
    log_path = os.path.join(LOGS, 'boot-%s.log' % args.name)
    qemu_cmd = [
        'qemu-system-x86_64', '-enable-kvm', '-cpu', 'host',
        '-m', str(args.mem), '-smp', '2',
        '-vga', 'std', '-global', 'VGA.vgamem_mb=64',
        '-no-reboot', '-display', 'none', '-monitor', 'none',
        '-kernel', VMLINUZ, '-initrd', INITRD,
        '-append', 'boot=live config console=ttyS0,115200 systemd.unit=graphical.target',
        '-drive', 'file=%s,media=cdrom,readonly=on,cache=none' % args.iso,
        '-nic', 'user,model=e1000', '-device', 'qemu-xhci,id=xhci', '-device', 'usb-tablet,bus=xhci.0',
        '-serial', 'unix:%s,server=on,wait=off' % sock,
    ]
    result = {'name': args.name, 'iso': args.iso, 'iso_bytes': os.path.getsize(args.iso),
              'qemu_cmd': qemu_cmd, 'desktop_ready': False, 'failure': None}
    t0 = time.perf_counter()
    p = subprocess.Popen(qemu_cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    con = None
    try:
        con = Console(sock, log_path)
        st, what, out = con.read_until(('login: ',), args.timeout, FAIL_WORDS)
        if st != 'marker':
            result['failure'] = '%s: %s' % (st, what)
        else:
            result['qemu_start_to_login_seconds'] = round(time.perf_counter() - t0, 2)
            con.send_line('user')
            st, what, out = con.read_until(('assword: ',), 30, FAIL_WORDS)
            if st != 'marker':
                result['failure'] = 'password prompt: %s %s' % (st, what)
            else:
                con.send_line('live')
                st, what, out = con.read_until(('$ ', '# '), 30, FAIL_WORDS)
                if st != 'marker':
                    result['failure'] = 'shell: %s %s' % (st, what)
                else:
                    result['qemu_start_to_shell_seconds'] = round(time.perf_counter() - t0, 2)
                    cmd = ('u=$(cut -d" " -f1 /proc/uptime); '
                           'while ! pgrep -x plasmashell >/dev/null 2>&1; do sleep 0.2; done; '
                           'p=$(pgrep -x plasmashell | head -1); '
                           'echo READY_INFO $u $(cut -d" " -f1 /proc/uptime) $p '
                           '$(awk \'{print $22}\' /proc/$p/stat) $(getconf CLK_TCK); '
                           'echo READY_DONE')
                    con.send_line(cmd)
                    st, what, out = con.read_until(('\nREADY_DONE',), args.timeout, FAIL_WORDS)
                    t_marker = time.perf_counter() - t0
                    if st == 'marker':
                        m = re.search(r'READY_INFO ([0-9.]+) ([0-9.]+) (\d+) (\d+) (\d+)', out.replace('\r', ''))
                        if m:
                            shell_up = float(m.group(1))
                            marker_up = float(m.group(2))
                            pid = int(m.group(3))
                            start_ticks = int(m.group(4))
                            hz = int(m.group(5))
                            host_offset = t_marker - marker_up
                            ready_seconds = host_offset + (start_ticks / float(hz))
                            result.update({
                                'desktop_ready': True,
                                'qemu_start_to_marker_seconds': round(t_marker, 2),
                                'shell_guest_uptime_seconds': shell_up,
                                'marker_guest_uptime_seconds': marker_up,
                                'plasma_pid': pid,
                                'plasma_start_ticks': start_ticks,
                                'clk_tck': hz,
                                'host_boot_start_offset_seconds': round(host_offset, 3),
                                'desktop_ready_seconds': round(ready_seconds, 2),
                            })
                        else:
                            result['failure'] = 'cannot parse READY_INFO'
                    else:
                        result['failure'] = 'desktop wait: %s %s' % (st, what)
    except Exception as exc:
        result['failure'] = 'exception: %s' % exc
    finally:
        if con:
            con.close()
        p.terminate()
        try:
            p.wait(timeout=10)
        except subprocess.TimeoutExpired:
            p.kill()
        if os.path.exists(sock):
            os.unlink(sock)
    out_json = os.path.join(LOGS, 'boot-%s.json' % args.name)
    with open(out_json, 'w') as f:
        json.dump(result, f, indent=2)
    print(json.dumps({k: v for k, v in result.items() if k != 'qemu_cmd'}, indent=2))
    return 0 if result.get('desktop_ready') else 1


if __name__ == '__main__':
    sys.exit(main())
