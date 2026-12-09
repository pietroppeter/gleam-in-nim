"""Hover over the corpus: the same editor session on two language servers.

For each corpus project (a directory of .corpus-cache with its manifest and its
packages downloaded), the session opens one module so that the server
compiles, then asks for the hover and the definition of every name in every
module of `src` (a sample when there are more than LIMIT), then shuts down.
The session goes to the reference `gleam lsp` and to the port's `gleamc lsp`,
one after the other, in the project's own directory (its `build/lsp` removed
before each), and the answers are compared.

  python3 drive.py REFERENCE PORT OUT.json [LIMIT] [PROJECT ...]

OUT.json gets, per project, the number of requests, how many answers are
identical, the warnings and errors each server published, and the first
differences.
"""

import json, os, random, re, shutil, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", "..", ".."))
CACHE = os.path.join(ROOT, ".corpus-cache")

NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
STRING = re.compile(r'"(?:[^"\\]|\\.)*"')


def utf16(s):
    return len(s.encode("utf-16-le")) // 2


def positions(code):
    """The start of every name outside comments and strings, as LSP positions."""
    out = []
    for line_no, line in enumerate(code.split("\n")):
        cut = line.find("//")
        visible = STRING.sub(lambda m: " " * len(m.group(0)), line)
        if cut >= 0 and visible[:cut].count('"') % 2 == 0 and "//" in visible:
            visible = visible[:visible.find("//")]
        for m in NAME.finditer(visible):
            out.append((line_no, utf16(line[:m.start()])))
    return out


def projects():
    for name in sorted(os.listdir(CACHE)):
        d = os.path.join(CACHE, name)
        if (os.path.isfile(os.path.join(d, "gleam.toml"))
                and os.path.isfile(os.path.join(d, "manifest.toml"))
                and os.path.isdir(os.path.join(d, "build", "packages"))
                and os.path.isdir(os.path.join(d, "src"))):
            yield name


def session(root, limit, seed=1912):
    modules = []
    for dirpath, _, files in os.walk(os.path.join(root, "src")):
        for f in sorted(files):
            if f.endswith(".gleam"):
                modules.append(os.path.join(dirpath, f))
    modules.sort()
    targets = []
    for path in modules:
        code = open(path, encoding="utf-8").read()
        for line, character in positions(code):
            targets.append((path, line, character))
    if len(targets) > limit:
        targets = sorted(random.Random(seed).sample(targets, limit))
    first = modules[0]
    msgs = [
        {"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {
            "processId": None, "rootUri": "file://" + root, "capabilities": {}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {"textDocument": {
            "uri": "file://" + first, "languageId": "gleam", "version": 1,
            "text": open(first, encoding="utf-8").read()}}},
    ]
    asked = {}
    n = 1
    for path, line, character in targets:
        at = {"textDocument": {"uri": "file://" + path},
              "position": {"line": line, "character": character}}
        for method in ("textDocument/hover", "textDocument/definition"):
            msgs.append({"jsonrpc": "2.0", "id": n, "method": method, "params": at})
            asked[n] = (method, os.path.relpath(path, root), line, character)
            n += 1
    msgs.append({"jsonrpc": "2.0", "id": n, "method": "shutdown", "params": None})
    msgs.append({"jsonrpc": "2.0", "method": "exit", "params": None})
    data = b""
    for m in msgs:
        body = json.dumps(m).encode()
        data += b"Content-Length: %d\r\n\r\n" % len(body) + body
    return data, asked


def split(raw):
    """The messages of a stream, read by offset (slicing off the rest after each
    message was quadratic on the long streams of every_request_everywhere)."""
    out, at = [], 0
    while at < len(raw):
        end = raw.find(b"\r\n\r\n", at)
        if end < 0:
            break
        length = int(raw[at:end].split(b":")[1])
        out.append(json.loads(raw[end + 4:end + 4 + length].decode()))
        at = end + 4 + length
    return out


def run(binary, root, data):
    shutil.rmtree(os.path.join(root, "build", "lsp"), ignore_errors=True)
    start = time.time()
    p = subprocess.run([binary, "lsp"], input=data, capture_output=True, cwd=root, timeout=1800)
    seconds = time.time() - start
    messages = split(p.stdout)
    answers = {m["id"]: m.get("result", m.get("error")) for m in messages
               if "id" in m and "method" not in m}
    published = {"warnings": 0, "errors": 0}
    for m in messages:
        if m.get("method") == "textDocument/publishDiagnostics":
            for d in m["params"]["diagnostics"]:
                if d.get("severity") == 1: published["errors"] += 1
                elif d.get("severity") == 2: published["warnings"] += 1
    return answers, published, seconds, p.returncode, p.stderr.decode(errors="replace")[-400:]


def main():
    reference, port, out = (os.path.abspath(a) for a in sys.argv[1:4])
    limit = int(sys.argv[4]) if len(sys.argv) > 4 else 2000
    chosen = sys.argv[5:] or list(projects())
    results = []
    for name in chosen:
        root = os.path.join(CACHE, name)
        data, asked = session(root, limit)
        want, want_pub, want_s, want_rc, want_err = run(reference, root, data)
        got, got_pub, got_s, got_rc, got_err = run(port, root, data)
        same = sum(1 for i in asked if want.get(i) == got.get(i))
        answered = sum(1 for i in asked if want.get(i) is not None)
        differences = []
        for i, (method, path, line, character) in sorted(asked.items()):
            if want.get(i) != got.get(i) and len(differences) < 20:
                differences.append({"method": method, "path": path, "line": line,
                                    "character": character, "want": want.get(i), "got": got.get(i)})
        r = {"project": name, "requests": len(asked), "identical": same,
             "answered": answered, "reference": want_pub, "port": got_pub,
             "seconds": {"reference": round(want_s, 2), "port": round(got_s, 2)},
             "exit": {"reference": want_rc, "port": got_rc}, "differences": differences}
        if got_rc != 0: r["port_stderr"] = got_err
        if want_rc != 0: r["reference_stderr"] = want_err
        results.append(r)
        print("%-40s %6d requests, %6d identical, %6d answered; warnings %s/%s; %.1fs/%.1fs"
              % (name, len(asked), same, answered, want_pub["warnings"], got_pub["warnings"],
                 want_s, got_s), flush=True)
    with open(out, "w") as f:
        json.dump(results, f, indent=1, sort_keys=True)


if __name__ == "__main__":
    main()
