#!/usr/bin/env python3
"""Serve the live-session smoke scripts and collect what the guest posts back.

GET  /<file>      -> serve from --root
POST /up/<name>   -> save the request body to --inbox/<name>

The guest reaches this server on QEMU user networking at http://10.0.2.2:<port>,
so it must be bound to the host loopback.
"""
import argparse
import http.server
import os
import re
import socket
import socketserver
import sys


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--root", required=True, help="directory served over GET")
    ap.add_argument("--inbox", required=True, help="directory for POSTed reports")
    ap.add_argument("--port", type=int, default=8099)
    ap.add_argument("--bind", default="127.0.0.1")
    a = ap.parse_args()
    os.makedirs(a.root, exist_ok=True)
    os.makedirs(a.inbox, exist_ok=True)

    class H(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, directory=a.root, **kwargs)

        def do_POST(self):
            m = re.fullmatch(r"/up/([A-Za-z0-9._-]{1,100})", self.path)
            if not m:
                self.send_error(404)
                return
            body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
            with open(os.path.join(a.inbox, m.group(1)), "wb") as fh:
                fh.write(body)
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok\n")

        def log_message(self, fmt, *args):
            sys.stderr.write("smoke-serve: %s %s\n" % (self.address_string(), fmt % args))

    class S(socketserver.ThreadingTCPServer):
        allow_reuse_address = True
        daemon_threads = True

        def server_bind(self):
            self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            super().server_bind()

    with S((a.bind, a.port), H) as srv:
        print("smoke-serve: http://%s:%d root=%s inbox=%s"
              % (a.bind, a.port, a.root, a.inbox), flush=True)
        srv.serve_forever()


main()
