#!/usr/bin/env python3
"""Log in on a QEMU serial console and run the smoke-test steps.

Called by scripts/smoke-harness.sh. Each step types one shell command into the
logged-in session and then waits for a marker file that the guest creates by
POSTing its report to the harness server - so the wait proves the upload path
works, and a session that hangs fails the step instead of blocking forever.

usage: smoke-console.py --sock S [--user U --pass P]
                        --step "cmd" @MARKER_FILE TIMEOUT [--step ...]

Exit status 0 when every step reached its marker, 1 otherwise.
"""
import argparse
import os
import socket
import sys
import time

CHUNK = 16          # bytes typed at a time, so the guest UART never drops input
CHUNK_PAUSE = 0.02  # seconds between chunks


class Console:
    def __init__(self, path, boot_timeout):
        deadline = time.time() + boot_timeout
        while True:
            try:
                self.sock = socket.socket(socket.AF_UNIX)
                self.sock.settimeout(5)
                self.sock.connect(path)
                break
            except OSError:
                if time.time() > deadline:
                    sys.exit("smoke-console: %s never appeared" % path)
                time.sleep(0.5)
        self.buf = ""

    def fill(self):
        try:
            chunk = self.sock.recv(4096)
        except socket.timeout:
            return False
        if not chunk:
            sys.exit("smoke-console: serial connection closed")
        data = chunk.decode("utf-8", "replace")
        sys.stdout.write(data)
        sys.stdout.flush()
        self.buf += data
        return True

    def expect(self, marker, timeout, what):
        deadline = time.time() + timeout
        while marker not in self.buf:
            if time.time() > deadline:
                sys.exit("smoke-console: timed out after %ss waiting for %r (%s)"
                         % (timeout, marker, what))
            self.fill()
        idx = self.buf.index(marker) + len(marker)
        self.buf = self.buf[idx:]
        return True

    def wait_file(self, path, timeout, what):
        deadline = time.time() + timeout
        while True:
            if os.path.exists(path) and os.path.getsize(path) > 0:
                return True
            if time.time() > deadline:
                sys.exit("smoke-console: timed out after %ss waiting for %s (%s)"
                         % (timeout, path, what))
            self.fill()

    def send(self, text):
        self.sock.sendall(text.encode())


def type_line(con, line):
    data = line.encode()
    for i in range(0, len(data), CHUNK):
        con.send(data[i:i + CHUNK].decode())
        time.sleep(CHUNK_PAUSE)
    con.send("\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--sock", required=True, help="QEMU serial unix socket")
    ap.add_argument("--user", default="user")
    ap.add_argument("--pass", dest="password", default="live")
    ap.add_argument("--boot-timeout", type=int, default=900)
    ap.add_argument("--step", nargs=3, action="append", default=[],
                    metavar=("CMD", "MARKER", "TIMEOUT"),
                    help="shell command, @file the guest uploads when done, timeout in seconds")
    a = ap.parse_args()

    con = Console(a.sock, a.boot_timeout)
    con.expect("login: ", a.boot_timeout, "boot")
    type_line(con, a.user)
    con.expect("assword: ", 120, "login password prompt")
    type_line(con, a.password)
    con.expect("$ ", 120, "shell prompt")
    print("\nsmoke-console: logged in as %s\n" % a.user, flush=True)

    failed = 0
    for cmd, marker, timeout in a.step:
        if not marker.startswith("@"):
            sys.exit("smoke-console: marker must be @FILE, got %r" % marker)
        print("smoke-console: run %r (waiting for %s, max %ss)"
              % (cmd, marker[1:], timeout), flush=True)
        type_line(con, cmd)
        try:
            con.wait_file(marker[1:], int(timeout), cmd)
        except SystemExit as exc:
            print(str(exc), file=sys.stderr)
            failed += 1
        else:
            print("\nsmoke-console: step done\n", flush=True)
    sys.exit(1 if failed else 0)


main()
