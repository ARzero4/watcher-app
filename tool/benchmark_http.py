#!/usr/bin/env python3
"""Bounded, non-persistent HTTP range benchmark. Python 3.10+ and curl 8+."""
import argparse
import http.server
import json
import os
import re
import shutil
import statistics
import subprocess
import threading
import time
from urllib.parse import urlsplit

MIB = 1024 * 1024

class Synthetic(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def do_GET(self):
        match = re.fullmatch(r"bytes=(\d+)-(\d+)", self.headers.get("Range", ""))
        if not match:
            self.send_error(400)
            return
        first, last = map(int, match.groups())
        if first > last or last >= self.server.length:
            self.send_error(416)
            return
        time.sleep(self.server.latency)
        self.send_response(206)
        self.send_header("Content-Range", f"bytes {first}-{last}/{self.server.length}")
        self.send_header("Content-Length", str(last - first + 1))
        self.end_headers()
        block = bytes(64 * 1024)
        sent = 0
        start = time.monotonic()
        try:
            while sent <= last - first:
                count = min(len(block), last - first + 1 - sent)
                self.wfile.write(block[:count])
                sent += count
                if self.server.rate:
                    time.sleep(max(0, sent / self.server.rate - (time.monotonic() - start)))
        except (BrokenPipeError, ConnectionResetError):
            pass


class SyntheticServer(http.server.ThreadingHTTPServer):
    # The benchmark supports 16 workers; the default listen backlog is smaller.
    request_queue_size = 64


def run(curl, url, protocol, workers, length, timeout):
    # One curl process with its multi handle, so HTTP/2 and 3 can multiplex.
    # Never output URL, headers other than Content-Range, credentials or response bodies.
    command = [curl, "--disable", "--parallel", "--parallel-max", str(workers)]
    wanted = {}
    for index in range(workers):
        first = length * index // workers
        last = length * (index + 1) // workers - 1
        wanted[index] = (first, last)
        if index:
            command += ["--next"]
        command += [
            protocol, "--silent", "--globoff", "--proto", "=http,https",
            "--connect-timeout", "5", "--max-time", str(timeout),
            "--max-filesize", str(last - first + 1),
            "--header", "Accept-Encoding: identity", "--range", f"{first}-{last}",
            "--output", os.devnull,
            "--write-out", f"{index}\t%{{http_code}}\t%{{size_download}}\t%{{http_version}}\t%{{time_starttransfer}}\t%header{{content-range}}\n",
            "--url", url,
        ]
    begin = time.monotonic()
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=timeout + 10)
    except subprocess.TimeoutExpired:
        return {"error": "benchmark timed out"}
    elapsed = time.monotonic() - begin
    rows = {}
    for line in result.stdout.splitlines():
        fields = line.split("\t")
        if len(fields) != 6:
            continue
        try:
            index, status, count = map(int, fields[:3])
            version, ttfb, header = fields[3:]
            match = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", header.strip())
            if index not in wanted or not match:
                continue
            first, last, total = map(int, match.groups())
            if status == 206 and (first, last) == wanted[index] and last < total and count == last-first+1:
                rows[index] = (count, version, float(ttfb), total)
        except ValueError:
            continue
    if result.returncode or len(rows) != workers or len({row[3] for row in rows.values()}) != 1:
        return {"error": "request failed, range ignored/mismatched, or transfer incomplete",
                "curl_exit": result.returncode, "valid_ranges": len(rows)}
    return {"mbps": round(length * 8 / elapsed / 1e6, 2),
            "seconds": round(elapsed, 3),
            "verified_range_bytes": length,
            "protocols": sorted({r[1] for r in rows.values()}),
            "median_ttfb_ms": round(statistics.median(r[2] for r in rows.values()) * 1000, 1)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", help="Optional authorized HTTPS file, at least --mib long; no redirects. Default: local synthetic server.")
    parser.add_argument("--mib", type=int, default=16)
    parser.add_argument("--workers", type=int, nargs="+", default=[1, 2, 4, 8])
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--timeout", type=int, default=30)
    parser.add_argument("--cap-mib-s", type=float, default=2, help="Synthetic per-connection rate; zero is unlimited.")
    parser.add_argument("--latency-ms", type=float, default=40, help="Synthetic per-request response delay.")
    args = parser.parse_args()
    if not (1 <= args.mib <= 256 and 1 <= args.repeat <= 5 and 2 <= args.timeout <= 120
            and all(1 <= n <= 16 for n in args.workers) and args.cap_mib_s >= 0 and args.latency_ms >= 0):
        parser.error("Invalid bounded benchmark parameters")
    curl = shutil.which("curl.exe" if os.name == "nt" else "curl")
    if not curl:
        parser.error("curl not found")
    version = subprocess.check_output([curl, "--version"], text=True)
    flags = [("--http1.1", "HTTP/1.1")]
    features = next((s.split() for s in version.splitlines() if s.startswith("Features:")), [])
    if args.url:
        uri = urlsplit(args.url)
        if uri.scheme != "https" or not uri.hostname or uri.username or uri.password:
            parser.error("External benchmark requires an authorized HTTPS URL without inline credentials")
        if "HTTP2" in features:
            flags.append(("--http2", "HTTP/2"))
        if "HTTP3" in features:
            flags.append(("--http3-only", "HTTP/3"))
    length = args.mib * MIB
    server = None
    if not args.url:
        server = SyntheticServer(("127.0.0.1", 0), Synthetic)
        server.daemon_threads = True
        server.length = length
        server.rate = args.cap_mib_s * MIB
        server.latency = args.latency_ms / 1000
        threading.Thread(target=server.serve_forever, daemon=True).start()
    url = args.url or f"http://127.0.0.1:{server.server_port}/data"
    failed = False
    try:
        print(json.dumps({"curl": version.splitlines()[0], "synthetic": not args.url,
                          "mib_per_run": args.mib, "protocols_requested": [p for _, p in flags]}), flush=True)
        for flag, label in flags:
            for workers in args.workers:
                for attempt in range(1, args.repeat + 1):
                    row = run(curl, url, flag, workers, length, args.timeout)
                    print(json.dumps({"requested": label, "workers": workers, "trial": attempt, **row}), flush=True)
                    failed |= "error" in row
    finally:
        if server:
            server.shutdown()
            server.server_close()
    return int(failed)

if __name__ == "__main__":
    raise SystemExit(main())
