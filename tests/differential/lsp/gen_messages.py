#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Writes the message scripts of tests/golden/lsp/messages: streams of framed
LSP messages as an editor writes them, with the pauses between bursts marked
(see port_trace.rs). Deterministic: the same seed writes the same files.

    python3 gen_messages.py OUT_DIR [COUNT] [SEED]
"""
import json
import os
import random
import sys

ROOT = "/home/user/project"

PATH_URIS = [
    "file://" + ROOT + "/src/app.gleam",
    "file://" + ROOT + "/src/app/router.gleam",
    "file://" + ROOT + "/test/app_test.gleam",
    "file://" + ROOT + "/gleam.toml",
    "file:///home/user/my%20project/src/app.gleam",
    "file:///home/user/caf%C3%A9/src/menu.gleam",
    "file:///home/user/café/src/menu.gleam",
    "file://localhost" + ROOT + "/src/app.gleam",
    "file://LOCALHOST" + ROOT + "/src/app.gleam",
    "FILE://" + ROOT + "/src/app.gleam",
    "file://" + ROOT + "/src/./app.gleam",
    "file://" + ROOT + "/src/nested/../app.gleam",
    "file://" + ROOT + "/src/%2e%2E/gleam.toml",
    "file://" + ROOT + "/src/app.gleam?query=1",
    "file://" + ROOT + "/src/app.gleam#fragment",
    "file:" + ROOT + "/src/app.gleam",
    "file:\\\\\\home\\user\\project\\src\\app.gleam",
    "file:///C:/Users/me/project/src/app.gleam",
    "file:///c%7C/Users/me/src/app.gleam",
    "file://server/C:/share/app.gleam",
    "file://" + ROOT + "/src/a%2Fb.gleam",
    "file://" + ROOT + "/src/odd name {1}.gleam",
    "file://" + ROOT + "/src/" + "%" + "zz.gleam",
    "  file://" + ROOT + "/src/app.gleam\t",
    "file://" + ROOT + "/src/\nsplit.gleam",
    "file://" + ROOT + "/",
    "file://" + ROOT + "/src/..",
]
# Each of these panics upstream (and raises in the port): rarely used.
BAD_URIS = [
    "untitled:Untitled-1",
    "file://server/share/app.gleam",
    "file://" + ROOT + "/src/%FF.gleam",
    "https://example.com/app.gleam",
    "src/app.gleam",
]

TEXTS = [
    "",
    "pub fn main() {\n  1\n}\n",
    "import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n",
    "pub const name = \"caf\u00e9 \u2615\"\n",
    "// tab\there, quote \" and backslash \\\n",
    "control \u0001\u001f end\r\n",
    "emoji \U0001F600 and \u00e8",
    "fn wobble() { todo }",
]


def uri(rng):
    if rng.random() < 0.015:
        return rng.choice(BAD_URIS)
    return rng.choice(PATH_URIS)


def position(rng):
    return {"line": rng.randint(0, 40), "character": rng.randint(0, 80)}


def range_(rng):
    return {"start": position(rng), "end": position(rng)}


def doc(rng):
    return {"uri": uri(rng)}


def good_doc(rng):
    # A request's URL is parsed when upstream reads the message, the port
    # reads it later (see messages.nim): requests hold good URLs only.
    return {"uri": rng.choice(PATH_URIS)}


def request_params(method, rng):
    at = {"textDocument": good_doc(rng), "position": position(rng)}
    if method == "textDocument/formatting":
        return {"textDocument": good_doc(rng), "options": {"tabSize": 2, "insertSpaces": True}}
    if method in ("textDocument/hover", "textDocument/definition",
                  "textDocument/typeDefinition", "textDocument/signatureHelp",
                  "textDocument/prepareRename", "textDocument/documentHighlight",
                  "textDocument/completion"):
        return at
    if method == "textDocument/references":
        return dict(at, context={"includeDeclaration": rng.random() < 0.5})
    if method == "textDocument/codeAction":
        return {"textDocument": good_doc(rng), "range": range_(rng), "context": {"diagnostics": []}}
    if method in ("textDocument/documentSymbol", "textDocument/foldingRange"):
        return {"textDocument": good_doc(rng)}
    if method == "textDocument/rename":
        return dict(at, newName="wibble")
    if method == "workspace/willRenameFiles":
        return {"files": [{"oldUri": rng.choice(PATH_URIS), "newUri": rng.choice(PATH_URIS)}]}
    return {"anything": [1, 2, 3]}


REQUESTS = [
    "textDocument/formatting", "textDocument/hover", "textDocument/definition",
    "textDocument/completion", "textDocument/codeAction", "textDocument/signatureHelp",
    "textDocument/documentSymbol", "textDocument/foldingRange", "textDocument/rename",
    "textDocument/prepareRename", "textDocument/typeDefinition", "textDocument/references",
    "textDocument/documentHighlight", "workspace/willRenameFiles",
]
UNKNOWN_REQUESTS = ["workspace/symbol", "textDocument/inlayHint", "textDocument/codeLens"]
UNKNOWN_NOTIFICATIONS = ["initialized", "$/cancelRequest", "$/setTrace", "workspace/didChangeConfiguration"]


def change(rng):
    if rng.random() < 0.35:
        c = {"range": range_(rng), "text": rng.choice(TEXTS)}
        if rng.random() < 0.3:
            c["rangeLength"] = rng.randint(0, 9)
        if rng.random() < 0.1:
            c["range"] = {"start": {"line": -1, "character": 0}, "end": position(rng)}
        return c
    return {"text": rng.choice(TEXTS)}


def notification(rng):
    r = rng.random()
    if r < 0.2:
        return "textDocument/didOpen", {"textDocument": {
            "uri": uri(rng), "languageId": "gleam", "version": rng.randint(0, 9),
            "text": rng.choice(TEXTS)}}
    if r < 0.55:
        n = rng.choice([0, 1, 1, 1, 2, 3])
        return "textDocument/didChange", {
            "textDocument": {"uri": uri(rng), "version": rng.randint(0, 99)},
            "contentChanges": [change(rng) for _ in range(n)]}
    if r < 0.65:
        params = {"textDocument": doc(rng)}
        if rng.random() < 0.4:
            params["text"] = rng.choice(TEXTS)
        return "textDocument/didSave", params
    if r < 0.75:
        return "textDocument/didClose", {"textDocument": doc(rng)}
    if r < 0.85:
        n = rng.choice([0, 1, 1, 2, 3])
        return "workspace/didChangeWatchedFiles", {
            "changes": [{"uri": uri(rng), "type": rng.randint(1, 3)} for _ in range(n)]}
    return rng.choice(UNKNOWN_NOTIFICATIONS), rng.choice([None, {}, {"value": 1}])


def request_id(rng):
    if rng.random() < 0.7:
        return rng.randint(0, 2_000_000_000)
    return rng.choice(["abc", "id-7", "92", "a b"])


def shuffled(obj, rng):
    keys = list(obj)
    rng.shuffle(keys)
    return {k: obj[k] for k in keys}


def frame(obj, rng):
    if rng.random() < 0.2:
        text = json.dumps(obj, indent=rng.choice([None, 2]), ensure_ascii=rng.random() < 0.5)
    else:
        text = json.dumps(obj, separators=(",", ":"), ensure_ascii=rng.random() < 0.5)
    data = text.encode("utf-8")
    headers = []
    name = rng.choice(["Content-Length", "Content-Length", "content-length", "CONTENT-LENGTH"])
    headers.append(f"{name}: {len(data)}")
    if rng.random() < 0.15:
        extra = "Content-Type: application/vscode-jsonrpc; charset=utf-8"
        headers.insert(rng.randint(0, 1), extra)
    return "".join(h + "\r\n" for h in headers).encode() + b"\r\n" + data


def message(obj, rng):
    if rng.random() < 0.8:
        obj = dict(obj, jsonrpc="2.0")
    return frame(shuffled(obj, rng), rng)


def script(rng):
    out = b""
    bursts = rng.randint(1, 8)
    has_reporter = False
    for b in range(bursts):
        for _ in range(rng.randint(0, 6)):
            r = rng.random()
            if r < 0.5:
                method, params = notification(rng)
                obj = {"method": method}
                if params is not None:
                    obj["params"] = params
                out += message(obj, rng)
            elif r < 0.75:
                method = rng.choice(REQUESTS)
                out += message({"id": request_id(rng), "method": method,
                                "params": request_params(method, rng)}, rng)
            elif r < 0.82:
                method = rng.choice(UNKNOWN_REQUESTS)
                out += message({"id": request_id(rng), "method": method,
                                "params": request_params(method, rng)}, rng)
            elif r < 0.88:
                if rng.random() < 0.5:
                    out += message({"id": request_id(rng), "result": rng.choice([None, 1, {"a": [True]}])}, rng)
                else:
                    out += message({"id": request_id(rng), "error": {"code": -32601, "message": "no"}}, rng)
            else:
                op = rng.choice(["begin", "end", "compile"]) if has_reporter else "new"
                has_reporter = True
                out += frame({"jsonrpc": "2.0", "method": "$/port/progress", "params": op}, rng)
        if b < bursts - 1:
            out += frame({"jsonrpc": "2.0", "method": "$/port/pause"}, rng)
    r = rng.random()
    if r < 0.3:
        out += message({"id": request_id(rng), "method": "shutdown"}, rng)
        out += message({"method": "exit"}, rng)
    elif r < 0.35:
        out += message({"id": request_id(rng), "method": "shutdown", "params": None}, rng)
        method, params = notification(rng)
        out += message({"method": method, "params": params}, rng)
    elif r < 0.38:
        # A broken frame at the end.
        out += rng.choice([b"Content-Length: 5\n\n{}", b"Content-Length: x\r\n\r\n",
                           b"Content-Type: a\r\n\r\n{}", b"Content-Length: 3\r\n\r\n{]}"])
    return out


def main():
    out_dir = sys.argv[1]
    count = int(sys.argv[2]) if len(sys.argv) > 2 else 150
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1912
    rng = random.Random(seed)
    os.makedirs(out_dir, exist_ok=True)
    for i in range(count):
        with open(os.path.join(out_dir, f"script_{i:03}.lsp"), "wb") as f:
            f.write(script(rng))


if __name__ == "__main__":
    main()
