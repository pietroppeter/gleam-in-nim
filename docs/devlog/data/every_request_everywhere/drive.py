"""Every request, everywhere: the editor session of *Hover over the corpus*,
with every request the language server answers at a position.

For each corpus project (as drive.py of hover_over_the_corpus, whose helpers
this reuses), the session opens one module, then at each name of a sample of
LIMIT names in the modules of `src` asks hover, definition, type definition,
references, document highlight, prepare rename, rename, signature help,
completion and code actions (a range of no width at the name), completion
again where the name ends, as while typing, and signature help just after the
next `)` of the line, where it answers; for each module
it asks folding ranges, document symbols and formatting. The session goes to
the reference `gleam lsp` and to the port's `gleamc lsp`, and the answers are
compared after putting in order what upstream keeps in a HashMap (the items of
completion, references and highlights, the edits of each file of a rename),
as tests/lsp_sessions.nim does.

  python3 drive.py REFERENCE PORT OUT.json [LIMIT] [PROJECT ...]

OUT.json gets, per project and per method, the requests and how many answers
are identical, and every difference (the first 40 of each project).
"""

import importlib.util, json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location(
    "hover", os.path.join(HERE, "..", "hover_over_the_corpus", "drive.py"))
hover = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hover)

AT = ["textDocument/hover", "textDocument/definition", "textDocument/typeDefinition",
      "textDocument/references", "textDocument/documentHighlight",
      "textDocument/prepareRename", "textDocument/rename", "textDocument/signatureHelp",
      "textDocument/completion", "textDocument/codeAction"]
WHOLE = ["textDocument/foldingRange", "textDocument/documentSymbol", "textDocument/formatting"]
END = ["textDocument/completion"]  # also asked where the name ends
UNORDERED = {"textDocument/completion", "textDocument/references",
             "textDocument/documentHighlight"}


def canonical(value):
    return json.dumps(value, sort_keys=True)


def sort_changes(node):
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "changes" and isinstance(value, dict):
                for uri in value:
                    value[uri] = sorted(value[uri], key=canonical)
            else:
                sort_changes(value)
    elif isinstance(node, list):
        for item in node:
            sort_changes(item)


def normalise(method, answer):
    if method in UNORDERED and isinstance(answer, list):
        answer = sorted(answer, key=canonical)
    if method == "textDocument/completion" and isinstance(answer, dict) and "items" in answer:
        answer = dict(answer, items=sorted(answer["items"], key=canonical))
    sort_changes(answer)
    return answer


def session(root, limit, seed=2026):
    modules = []
    for dirpath, _, files in os.walk(os.path.join(root, "src")):
        for f in sorted(files):
            if f.endswith(".gleam"):
                modules.append(os.path.join(dirpath, f))
    modules.sort()
    targets = []
    lines_of = {}
    for path in modules:
        code = open(path, encoding="utf-8").read()
        lines = lines_of[path] = code.split("\n")
        for line, character in hover.positions(code):
            text = lines[line]
            name = hover.NAME.match(text, len(text.encode("utf-16-le")[:2 * character].decode("utf-16-le")))
            targets.append((path, line, character, name.group(0) if name else "x"))
    if len(targets) > limit:
        import random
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

    def ask(method, params, where):
        nonlocal n
        msgs.append({"jsonrpc": "2.0", "id": n, "method": method.split("@")[0], "params": params})
        asked[n] = (method,) + where
        n += 1

    for path in modules:
        doc = {"textDocument": {"uri": "file://" + path}}
        for method in WHOLE:
            params = dict(doc)
            if method == "textDocument/formatting":
                params["options"] = {"tabSize": 2, "insertSpaces": True}
            ask(method, params, (os.path.relpath(path, root), -1, -1))
    for path, line, character, name in targets:
        doc = {"uri": "file://" + path}
        pos = {"line": line, "character": character}
        at = {"textDocument": doc, "position": pos}
        where = (os.path.relpath(path, root), line, character)
        for method in AT:
            if method == "textDocument/references":
                params = dict(at, context={"includeDeclaration": True})
            elif method == "textDocument/rename":
                params = dict(at, newName="renamed" if name[0].islower() or name[0] == "_" else "Renamed")
            elif method == "textDocument/codeAction":
                params = {"textDocument": doc, "range": {"start": pos, "end": pos},
                          "context": {"diagnostics": []}}
            else:
                params = at
            ask(method, params, where)
        end = {"line": line, "character": character + len(name.encode("utf-16-le")) // 2}
        for method in END:
            ask(method + "@end", {"textDocument": doc, "position": end}, (where[0], line, end["character"]))
        # Signature help answers inside a call but not on an argument: ask just
        # after the next `)` of the line, where the call's span ends.
        text = lines_of[path][line]
        start = len(text.encode("utf-16-le")[:2 * character].decode("utf-16-le"))
        close = text.find(")", start)
        if close >= 0:
            paren = {"line": line, "character": len(text[:close + 1].encode("utf-16-le")) // 2}
            ask("textDocument/signatureHelp@paren", {"textDocument": doc, "position": paren},
                (where[0], line, paren["character"]))
    msgs.append({"jsonrpc": "2.0", "id": n, "method": "shutdown", "params": None})
    msgs.append({"jsonrpc": "2.0", "method": "exit", "params": None})
    data = b""
    for m in msgs:
        body = json.dumps(m).encode()
        data += b"Content-Length: %d\r\n\r\n" % len(body) + body
    return data, asked


def main():
    reference, port, out = (os.path.abspath(a) for a in sys.argv[1:4])
    limit = int(sys.argv[4]) if len(sys.argv) > 4 else 100
    chosen = sys.argv[5:] or list(hover.projects())
    results = []
    for name in chosen:
        root = os.path.join(hover.CACHE, name)
        data, asked = session(root, limit)
        want, want_pub, want_s, want_rc, want_err = hover.run(reference, root, data)
        got, got_pub, got_s, got_rc, got_err = hover.run(port, root, data)
        by_method = {}
        differences = []
        for i, (method, path, line, character) in sorted(asked.items()):
            w = normalise(method.split("@")[0], want.get(i))
            g = normalise(method.split("@")[0], got.get(i))
            row = by_method.setdefault(method, {"requests": 0, "identical": 0, "answered": 0})
            row["requests"] += 1
            row["answered"] += w is not None
            if canonical(w) == canonical(g):
                row["identical"] += 1
            elif len(differences) < 40:
                differences.append({"method": method, "path": path, "line": line,
                                    "character": character, "want": w, "got": g})
        same = sum(r["identical"] for r in by_method.values())
        r = {"project": name, "requests": len(asked), "identical": same,
             "methods": by_method, "reference": want_pub, "port": got_pub,
             "seconds": {"reference": round(want_s, 2), "port": round(got_s, 2)},
             "exit": {"reference": want_rc, "port": got_rc}, "differences": differences}
        if got_rc != 0: r["port_stderr"] = got_err
        if want_rc != 0: r["reference_stderr"] = want_err
        results.append(r)
        print("%-40s %6d requests, %6d identical; %.1fs/%.1fs"
              % (name, len(asked), same, want_s, got_s), flush=True)
        with open(out, "w") as f:
            json.dump(results, f, indent=1, sort_keys=True)


if __name__ == "__main__":
    main()
