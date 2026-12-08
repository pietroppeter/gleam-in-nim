#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Writes tests/golden/lsp/messages/urls.jsonl: URLs an editor could send, made
of pieces that exercise the parsing of file URLs (see port_trace.rs).

    python3 gen_urls.py OUT_FILE [COUNT] [SEED]
"""
import json
import random
import sys

SCHEMES = ["file:", "file:", "file:", "FILE:", "File:", "file", "http:", "untitled:", "", "f1le:"]
STARTS = ["///", "///", "//", "/", "", "\\\\\\", "\\\\", "/\\", "////"]
HOSTS = ["", "", "", "localhost", "LocalHost", "server", "%6cocalhost", "C:", "c|", "a b",
         "exa%mple", "127.0.0.1", "[::1]", "café", "xn--caf-dma", "local%host"]
SEGMENTS = ["home", "user", "project", "src", "app.gleam", ".", "..", "%2e", "%2E%2e", ".%2E",
            "a%20b", "café", "caf%C3%A9", "%FF", "%zz", "%", "C:", "d|", "q?x", "f#y",
            "sp ace", "{b}", "\t", "\n", "a\\b", "", "\u0001", "%00", "\U0001F600", "<>", "`"]


def url(rng):
    s = rng.choice(SCHEMES) + rng.choice(STARTS)
    if s.endswith("//") and rng.random() < 0.5:
        s += rng.choice(HOSTS)
    parts = [rng.choice(SEGMENTS) for _ in range(rng.randint(0, 6))]
    s += "/".join(parts)
    if rng.random() < 0.1:
        s = rng.choice([" ", "\u0000", "\t"]) + s + rng.choice([" ", "", "\u001f"])
    return s


def main():
    out = sys.argv[1]
    count = int(sys.argv[2]) if len(sys.argv) > 2 else 2000
    rng = random.Random(int(sys.argv[3]) if len(sys.argv) > 3 else 1912)
    with open(out, "w") as f:
        for _ in range(count):
            f.write(json.dumps(url(rng)) + "\n")


if __name__ == "__main__":
    main()
