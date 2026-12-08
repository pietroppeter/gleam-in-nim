#!/usr/bin/env python3
# Writes the documents of the differential test of the Markdown renderer:
#   inputs.py OUT.bin OUT.names
# OUT.bin holds the documents separated by NUL bytes, OUT.names one name a line.
# The documents: the inputs of pulldown-cmark's own test suite (the crate in the
# cargo registry), every Markdown file of the corpus (.corpus-cache), and every
# run of doc comments (`///`) and module comments (`////`) of its Gleam files,
# with the first space of each line removed as Gleam does before rendering.
import glob, os, re, sys

out_bin, out_names = sys.argv[1], sys.argv[2]
root = os.path.abspath(os.path.join(os.path.dirname(__file__), "../../.."))
docs = []

for path in sorted(glob.glob(os.path.expanduser(
        "~/.cargo/registry/src/*/pulldown-cmark-0.13.4/tests/suite/*.rs"))):
    src = open(path, encoding="utf-8").read()
    for k, m in enumerate(re.finditer(r'let original = r##"(.*?)"##;', src, re.S)):
        docs.append((f"suite/{os.path.basename(path)}#{k}", m.group(1)))

corpus = os.path.join(root, ".corpus-cache")
for path in sorted(glob.glob(corpus + "/**/*.md", recursive=True)):
    try:
        text = open(path, encoding="utf-8").read()
    except UnicodeDecodeError:
        continue
    if "\0" not in text:
        docs.append((os.path.relpath(path, corpus), text))

def comment(lines):
    return "\n".join(l[1:] if l.startswith(" ") else l for l in lines)

for path in sorted(glob.glob(corpus + "/**/*.gleam", recursive=True)):
    try:
        lines = open(path, encoding="utf-8").read().split("\n")
    except UnicodeDecodeError:
        continue
    for prefix in ("////", "///"):
        run, start = [], 0
        for n, line in enumerate(lines + [""]):
            s = line.lstrip()
            if s.startswith(prefix) and (prefix == "////" or not s.startswith("////")):
                if not run:
                    start = n + 1
                run.append(s[len(prefix):])
            elif run:
                docs.append((f"{os.path.relpath(path, corpus)}:{start}{prefix}", comment(run)))
                run = []

docs = [(n, d) for n, d in docs if "\0" not in d]
with open(out_bin, "wb") as f:
    f.write(b"\0".join(d.encode("utf-8") for _, d in docs))
with open(out_names, "w", encoding="utf-8") as f:
    f.write("\n".join(n for n, _ in docs) + "\n")
print(f"{len(docs)} documents", file=sys.stderr)
