#!/usr/bin/env python3
"""Tiny forward proxy for the emulator harness.

Some emulator images hand the guest a resolver that never works, even though
the host has DNS. Termux then cannot reach the package mirrors, and every
install fails before the test starts.

This listens on the host. QEMU exposes the host loopback as 10.0.2.2, so the
guest can use ``http://10.0.2.2:<port>`` as its proxy. The proxy resolves
names on the host, where DNS works, and tunnels HTTPS with CONNECT so TLS is
still end to end.

Usage: http-proxy.py [--port 8899] [--bind 0.0.0.0]
"""

from __future__ import annotations

import argparse
import socket
import threading
from urllib.parse import urlsplit

BUFFER = 65536


def pump(src: socket.socket, dst: socket.socket) -> None:
    try:
        while True:
            chunk = src.recv(BUFFER)
            if not chunk:
                break
            dst.sendall(chunk)
    except OSError:
        pass
    finally:
        try:
            dst.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def read_headers(conn: socket.socket) -> bytes:
    data = b""
    while b"\r\n\r\n" not in data:
        chunk = conn.recv(4096)
        if not chunk:
            break
        data += chunk
        if len(data) > 64 * 1024:
            break
    return data


def handle(conn: socket.socket) -> None:
    upstream: socket.socket | None = None
    try:
        request = read_headers(conn)
        if not request:
            return
        head, _, rest = request.partition(b"\r\n\r\n")
        lines = head.split(b"\r\n")
        try:
            method, target, version = lines[0].decode("latin1").split(" ", 2)
        except ValueError:
            conn.sendall(b"HTTP/1.1 400 Bad Request\r\n\r\n")
            return

        if method.upper() == "CONNECT":
            host, _, port = target.rpartition(":")
            if not host:
                host, port = target, "443"
            upstream = socket.create_connection((host, int(port)), timeout=30)
            conn.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
        else:
            parts = urlsplit(target)
            if not parts.hostname:
                conn.sendall(b"HTTP/1.1 400 Bad Request\r\n\r\n")
                return
            upstream = socket.create_connection(
                (parts.hostname, parts.port or 80), timeout=30
            )
            path = parts.path or "/"
            if parts.query:
                path += "?" + parts.query
            # Rewrite the absolute request line to origin form but keep every
            # header and the terminating blank line. Sending only the request
            # line makes the origin wait for the rest of the headers and
            # answer 408 Request Timeout after its read timeout.
            head_lines = head.split(b"\r\n")
            head_lines[0] = f"{method} {path} {version}".encode("latin1")
            upstream.sendall(b"\r\n".join(head_lines) + b"\r\n\r\n" + rest)

        threading.Thread(target=pump, args=(upstream, conn), daemon=True).start()
        pump(conn, upstream)
    except (OSError, ValueError):
        try:
            conn.sendall(b"HTTP/1.1 502 Bad Gateway\r\n\r\n")
        except OSError:
            pass
    finally:
        for sock in (upstream, conn):
            if sock is not None:
                try:
                    sock.close()
                except OSError:
                    pass


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8899)
    parser.add_argument("--bind", default="0.0.0.0")
    args = parser.parse_args()

    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind((args.bind, args.port))
        listener.listen(64)
        print(f"proxy listening on {args.bind}:{args.port}", flush=True)
        while True:
            conn, _ = listener.accept()
            threading.Thread(target=handle, args=(conn,), daemon=True).start()


if __name__ == "__main__":
    raise SystemExit(main())
