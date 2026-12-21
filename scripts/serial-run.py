#!/usr/bin/env python3
"""Log in on a QEMU serial console and run shell commands, offline.

Unlike smoke-console.py this needs no HTTP server: it types one command line,
waits for the __RC=<status>__ sentinel the command prints, and keeps the
console output between the two.

usage: serial-run.py --sock S --user U --pass P [--boot-timeout 900]
                     [--log FILE] (--cmd 'shell line' | --cmd-file FILE)...

Each --cmd is joined into one line (newlines become '; '). Every step gets
__RC=0__ on success; the process exits 1 when any step reports another status
or the boot does not reach a login prompt.
"""
import argparse
import os
import re
import socket
import sys
import time

CHUNK = 8
CHUNK_PAUSE = 0.04
LINE_PAUSE = 0.5
ANSI = re.compile(r'\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07|\r')


def clean(text):
    return ANSI.sub('', text)


class Console:
    def __init__(self, path, log, step_timeout=1800):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(1.0)
        self.sock.connect(path)
        self.buf = ''
        self.log = log
        self.step_timeout = step_timeout

    def read(self, timeout=1.0):
        end = time.time() + timeout
        while time.time() < end:
            try:
                data = self.sock.recv(4096)
            except socket.timeout:
                continue
            except OSError:
                break
            if not data:
                break
            text = clean(data.decode('utf-8', 'replace'))
            self.buf += text
            if self.log:
                self.log.write(text)
                self.log.flush()
        return self.buf

    def wait(self, pattern, timeout):
        end = time.time() + timeout
        rx = re.compile(pattern, re.I)
        while time.time() < end:
            if rx.search(self.buf):
                return rx.search(self.buf)
            self.read(1.0)
        raise SystemExit('serial: %r not seen in %ss; tail:\n%s'
                         % (pattern, timeout, self.buf[-2000:]))

    def send(self, text):
        data = text.encode()
        try:
            for i in range(0, len(data), CHUNK):
                self.sock.sendall(data[i:i + CHUNK])
                time.sleep(CHUNK_PAUSE)
        except (BrokenPipeError, ConnectionResetError) as exc:
            raise SystemExit(f'serial: connection closed while sending: {exc}')

    def line(self, text):
        self.send(text + '\n')
        time.sleep(LINE_PAUSE)

    def run(self, command):
        start = len(self.buf)
        self.line(command + ' ; echo __RC=$?__')
        m = None
        end = time.time() + self.step_timeout
        while time.time() < end:
            m = re.search(r'__RC=(\d+)__', self.buf[start:])
            if m:
                break
            self.read(1.0)
        if not m:
            raise SystemExit('serial: no status for %r; tail:\n%s'
                             % (command[:80], self.buf[-3000:]))
        body = self.buf[start:self.buf.rindex('__RC=')]
        body = re.sub(r'^.*?%s' % re.escape(command[:20]), '', body, count=1,
                      flags=re.S)
        print(body.strip('\n'), flush=True)
        return int(m.group(1))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--sock', required=True)
    ap.add_argument('--user', required=True)
    ap.add_argument('--pass', dest='password', required=True)
    ap.add_argument('--boot-timeout', type=float, default=900)
    ap.add_argument('--log', default=None)
    ap.add_argument('--cmd', action='append', default=[])
    ap.add_argument('--cmd-file', action='append', default=[])
    ap.add_argument('--step-timeout', type=float, default=1800)
    a = ap.parse_args()

    commands = list(a.cmd)
    for path in a.cmd_file:
        with open(path) as f:
            commands.append(' '.join(line.strip() for line in f
                                     if line.strip() and not line.startswith('#')))

    log = open(a.log, 'w') if a.log else None
    con = Console(a.sock, log, a.step_timeout)
    # A getty prints its prompt once. If the harness connects after the boot
    # finished, that prompt is already lost, so ask for it: a newline makes
    # agetty print a fresh one.
    pattern = re.compile(r'login:\s*$|(\w[\w.-]*) login:', re.I)
    shell = re.compile(r'[$#] $')
    deadline = time.time() + a.boot_timeout
    while time.time() < deadline:
        if pattern.search(con.buf) or shell.search(con.buf[-300:]):
            break
        con.read(1.0)
        if not pattern.search(con.buf):
            # The UART may still be in firmware: a full send buffer is a
            # missed nudge, not the end of the wait.
            try:
                con.send('\n')
            except socket.timeout:
                pass
            time.sleep(3)
    else:
        raise SystemExit('serial: no login prompt in %ss; tail:\n%s'
                         % (a.boot_timeout, con.buf[-2000:]))
    # A previous step may have left the session logged in, so a prompt without
    # a login is normal; only log in when the getty asks for a user.
    if not shell.search(con.buf[-300:]):
        con.line(a.user)
        con.wait(r'[Pp]assword:', 60)
        con.line(a.password)
        con.wait(r'[$#] ', 120)
    time.sleep(2)
    con.buf = ''

    rc = 0
    for command in commands:
        status = con.run(command)
        if status != 0:
            print('serial: command failed (%d): %s' % (status, command[:100]),
                  file=sys.stderr, flush=True)
            rc = 1
    if log:
        log.close()
    return rc


if __name__ == '__main__':
    sys.exit(main())
