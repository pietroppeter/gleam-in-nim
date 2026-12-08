"""Whole editor sessions with a language server, for the server loop (server.rs).

Each recorded language server test of tests/golden/lsp/cases.jsonl whose project
has no dependency becomes a real project on disk (gleam.toml, the modules under
src, test and dev) and a session: initialize, open the module with the cursor,
the test's request, then formatting, an edit in memory that adds a function,
the symbols of the edited module, save, close, shutdown, exit. The session runs on `gleam lsp` (the
reference) and what the server sends back is recorded, one line per session,
in tests/golden/lsp/sessions.jsonl. tests/test_lsp_sessions.nim replays the
same sessions on the port's server and compares every message.

  python3 sessions.py record GLEAM [COUNT] [SEED]

A project lives in /tmp/gleam-lsp-sessions/N: the URIs in the answers carry the
path, so the port replays each session in the same directory.
"""

import json, os, random, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
CASES = os.path.join(ROOT, "tests", "golden", "lsp", "cases.jsonl")
OUT = os.path.join(ROOT, "tests", "golden", "lsp", "sessions.jsonl")
BASE = "/tmp/gleam-lsp-sessions"


def has_deps(d):
    return any(d[k] for k in ("hex", "dep", "packages", "dev_hex", "indirect_hex"))


def files_of(d):
    files = {"gleam.toml": 'name = "app"\nversion = "1.0.0"\n'}
    for name, code in d["modules"]:
        files["src/%s.gleam" % name] = code
    files["src/app.gleam"] = d["src"]
    for name, code in d["test_modules"]:
        files["test/%s.gleam" % name] = code
    for name, code in d["dev"]:
        files["dev/%s.gleam" % name] = code
    return files


def requests(d, uri):
    """The requests of the test, by the file it comes from."""
    kind = d["test"].split("::")[1]
    extra = d.get("extra", {})
    doc = {"uri": uri}
    position = {"line": d["line"], "character": d["character"]}
    at = {"textDocument": doc, "position": position}
    if kind == "hover":
        return [("textDocument/hover", at)]
    if kind == "definition":
        return [("textDocument/definition", at), ("textDocument/typeDefinition", at)]
    if kind == "completion":
        return [("textDocument/completion", at)]
    if kind == "signature_help":
        return [("textDocument/signatureHelp", at)]
    if kind == "reference":
        return [("textDocument/references", dict(at, context={"includeDeclaration": True}))]
    if kind == "document_highlight":
        return [("textDocument/documentHighlight", at)]
    if kind == "folding_range":
        return [("textDocument/foldingRange", {"textDocument": doc})]
    if kind == "document_symbols":
        return [("textDocument/documentSymbol", {"textDocument": doc})]
    if kind == "action":
        r = json.loads(extra["range"])
        rng = {"start": {"line": r[0], "character": r[1]}, "end": {"line": r[2], "character": r[3]}}
        return [("textDocument/codeAction",
                 {"textDocument": doc, "range": rng, "context": {"diagnostics": []}})]
    if kind == "rename":
        out = [("textDocument/prepareRename", at)]
        if "new_name" in extra:
            out.append(("textDocument/rename", dict(at, newName=extra["new_name"])))
        return out
    raise ValueError(kind)


def session(n, d):
    root = os.path.join(BASE, str(n))
    origin = d.get("origin", "src")
    module = d.get("module", "app")
    path = "%s/%s/%s.gleam" % (root, {"src": "src", "test": "test", "dev": "dev"}[origin], module)
    uri = "file://" + path
    files = files_of(d)
    text = files.get(os.path.relpath(path, root), "")
    msgs = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
            "processId": None, "rootUri": "file://" + root,
            "capabilities": {"workspace": {"didChangeWatchedFiles": {"dynamicRegistration": True}},
                             "window": {"workDoneProgress": True}}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {"textDocument": {
            "uri": uri, "languageId": "gleam", "version": 1, "text": text}}},
    ]
    next_id = 2
    doc = {"textDocument": {"uri": uri}}
    edited = text + "\nfn added_by_the_session() {\n  1\n}\n"
    later = [
        ("textDocument/formatting", dict(doc, options={"tabSize": 2, "insertSpaces": True})),
        ("textDocument/didChange", {"textDocument": {"uri": uri, "version": 2},
                                    "contentChanges": [{"text": edited}]}),
        ("textDocument/documentSymbol", doc),
        ("textDocument/didSave", doc),
        ("textDocument/didClose", doc),
    ]
    for method, params in requests(d, uri) + later:
        if method.startswith("textDocument/did"):
            msgs.append({"jsonrpc": "2.0", "method": method, "params": params})
            continue
        msgs.append({"jsonrpc": "2.0", "id": next_id, "method": method, "params": params})
        next_id += 1
    msgs.append({"jsonrpc": "2.0", "id": next_id, "method": "shutdown", "params": None})
    msgs.append({"jsonrpc": "2.0", "method": "exit", "params": None})
    return {"n": n, "test": d["test"], "root": root, "files": files, "input": msgs}


def write_project(s):
    shutil.rmtree(s["root"], ignore_errors=True)
    for rel, content in s["files"].items():
        p = os.path.join(s["root"], rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(content)


def frame(msgs):
    data = b""
    for m in msgs:
        body = json.dumps(m).encode()
        data += b"Content-Length: %d\r\n\r\n" % len(body) + body
    return data


def split(raw):
    """The bodies of the messages of a stream."""
    out = []
    while raw:
        head, _, rest = raw.partition(b"\r\n\r\n")
        length = int(head.split(b":")[1])
        out.append(rest[:length].decode())
        raw = rest[length:]
    return out


def run(gleam, s):
    write_project(s)
    p = subprocess.run([gleam, "lsp"], input=frame(s["input"]), capture_output=True,
                       cwd=s["root"], timeout=120)
    shutil.rmtree(s["root"], ignore_errors=True)
    return dict(s, output=split(p.stdout), status=p.returncode)


def main():
    if len(sys.argv) < 3 or sys.argv[1] != "record":
        sys.exit(__doc__)
    gleam = os.path.abspath(sys.argv[2])
    count = int(sys.argv[3]) if len(sys.argv) > 3 else 400
    seed = int(sys.argv[4]) if len(sys.argv) > 4 else 1912
    cases = [json.loads(l) for l in open(CASES)]
    cases = [d for d in cases if not has_deps(d)]
    random.Random(seed).shuffle(cases)
    sessions = [session(n, d) for n, d in enumerate(cases[:count])]
    with ThreadPoolExecutor(4) as pool:
        done = list(pool.map(lambda s: run(gleam, s), sessions))
    with open(OUT, "w") as f:
        for s in done:
            f.write(json.dumps(s, sort_keys=True) + "\n")
    print("%d sessions in %s" % (len(done), os.path.relpath(OUT, ROOT)))


if __name__ == "__main__":
    main()
