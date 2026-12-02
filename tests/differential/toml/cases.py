"""Cases of the differential test of TOML, one document per line, hex encoded.

    python3 cases.py CRATES GLEAM_REF [SEED COUNT [FILES...]]

- the inputs of the unit tests of toml_parser (CRATES is the directory of the crate sources,
  usually ~/.cargo/registry/src/index.crates.io-*), alone, as a value and as a key;
- every gleam.toml and manifest.toml of the pinned Gleam checkout (GLEAM_REF);
- COUNT random mutations of those (SEED fixes them);
- FILES, any other TOML files (not committed: run.sh real uses the files of the machine).
"""
import glob
import os
import random
import re
import sys

MAX_SIZE = int(os.environ.get("TOML_MAX_SIZE", "6000"))


def rust_literals(text):
    """The string literals of a Rust file that open a tuple: the inputs of the test tables."""
    out = []
    i = 0
    pattern = re.compile(r'(\()\s*(r(#*)"|")')
    while True:
        m = pattern.search(text, i)
        if not m:
            break
        start = m.start(2)
        if text[start] == "r":
            hashes = m.group(3)
            body_start = m.end(2)
            end = text.index('"' + hashes, body_start)
            out.append(text[body_start:end])
            i = end + 1 + len(hashes)
        else:
            j = start + 1
            buf = []
            while text[j] != '"':
                c = text[j]
                if c == "\\":
                    n = text[j + 1]
                    if n == "u":
                        close = text.index("}", j)
                        buf.append(chr(int(text[j + 3:close], 16)))
                        j = close + 1
                        continue
                    if n == "\n":  # line continuation: skip the newline and leading spaces
                        j += 2
                        while text[j] in " \t\n":
                            j += 1
                        continue
                    buf.append({"n": "\n", "t": "\t", "r": "\r", "0": "\0", "\\": "\\",
                                '"': '"', "'": "'"}[n])
                    j += 2
                    continue
                buf.append(c)
                j += 1
            out.append("".join(buf))
            i = j + 1
    return out


def upstream_inputs(crates):
    base = sorted(glob.glob(os.path.join(crates, "toml_parser-1.1.3+spec-1.1.0")))[0]
    found = []
    for rel in ["src/lexer/test.rs", "src/decoder/string.rs", "src/decoder/scalar.rs"]:
        found += rust_literals(open(os.path.join(base, rel), encoding="utf-8").read())
    seen = set()
    out = []
    for s in found:
        for doc in (s, "x = " + s + "\n", s + " = 1\n"):
            if doc not in seen:
                seen.add(doc)
                out.append(doc)
    return out


def gleam_files(ref):
    out = []
    for name in ("gleam.toml", "manifest.toml"):
        for path in sorted(glob.glob(os.path.join(ref, "**", name), recursive=True)):
            text = open(path, encoding="utf-8").read()
            if len(text) <= MAX_SIZE:
                out.append(text)
    return out


PIECES = ["[", "]", "[[", "]]", "{", "}", "=", ",", ".", '"', "'", '"""', "'''", "\\", "\n",
          "\r", "\r\n", " ", "\t", "#", "0x", "0o", "0b", "0d", "_", "+", "-", "e", "E", ":",
          "\u00e9", "\u20ac", "\U0001f600", "\0", "\x7f", "\x1b", "1979-05-27", "07:32:00",
          "T", "Z", "true", "false", "inf", "nan", "\\u", "\\U", "\\x", "\\n", "a", "1", "0",
          "1.5", "00", "a.b", "x = ", "[t]\n", "[[t]]\n", "\ufeff"]


# Documents for the second layer (crate toml): tables defined twice, dotted keys into other
# values, arrays of tables, dates, and columns after wide characters.
TABLES = [
    "[a]\n[a]\n", "[a.b]\n[a]\n", "[a]\n[a.b]\n", "a.b = 1\n[a]\n", "[a]\nb.c = 1\n[a.b]\n",
    "[[a]]\n[a]\n", "[a]\n[[a]]\n", "[[a]]\n[[a]]\nb = 1\n[a.c]\n", "[[a.b]]\n[a]\nc = 1\n",
    "a = [1]\n[a.b]\n", "a = 1\na.b = 2\n", "x = {a = 1}\n[x.b]\n", "x = {a = 1}\nx.b = 2\n",
    "x = {a.b = 1, a.c = 2}\n", "x = {a.b = 1, a = 2}\n", "x = {a = 1, a = 2}\n",
    "x = {a = {b = 1}, a.c = 2}\n", "a = 1\na = 2\n", "\"a\" = 1\na = 2\n", "a.'b'.\"c\" = 1\n",
    "[a]\nb = 1\n[a]\nc = 2\n", "[ a . b ]\n[ a ]\n", "[[ a ]]\nb = [ { c = 1 } ]\n",
    "d = 1979-05-27\n", "d = 1979-05-27T07:32:00Z\n", "d = 1979-05-27 07:32:00.999999-07:00\n",
    "d = 07:32:00\n", "d = 07:32\n", "d = 1979-13-27\n", "d = 1979-02-29\n", "d = 2000-02-29\n",
    "d = 1900-02-29\n", "d = 1979-04-31\n", "d = 1979-05-27T25:00:00\n", "d = 1979-05-27T07:60\n",
    "d = 1979-05-27T07:32:61\n", "d = 1979-05-27T07:32:00+24:01\n", "d = 1979-05-27T07:32:00+23:60\n",
    "d = 1979-05-27T07:32:00.1234567891Z\n", "d = 1979-5-27\n", "d = 79-05-27\n", "d = 1979-05-7\n",
    "d = 1979-05-27X07:32\n", "d = 1979-05-27T7:32\n", "d = 1979-05-27T07:32:00.\n",
    "d = 1979-05-27T07:32:00Zx\n", "d = 1979-05-27T07:32:00+07\n", "d = 1979-05-27t07:32:00z\n",
    "d = 1979-05\n", "d = 1979-\n", "d = 12:\n", "d = 12:3x\n", "d = 1979-05-27T\n",
    "\u00e9t\u00e9 = \"\u20ac\" bad\n", "a = \"\U0001f600\" x\n", "a = 1\r\nb = 2 x\r\n",
    "a = 1\rb = 2\n", "\ufeffa = 1 x\n", "a = \"x\ty\" z\n", "x = [1, 2,\n  3 4]\n",
    # past the recursion limit of 80
    "a = " + "[" * 90 + "]" * 90 + "\n", "a = " + "{b = " * 90 + "1" + "}" * 90 + "\n",
    ".".join(["k"] * 85) + " = 1\n", "[" + ".".join(["k"] * 85) + "]\n",
]


def mutate(rng, doc):
    doc = list(doc)
    for _ in range(rng.randint(1, 4)):
        op = rng.random()
        at = rng.randint(0, len(doc))
        if op < 0.5:
            doc[at:at] = list(rng.choice(PIECES))
        elif op < 0.8 and doc:
            n = rng.randint(1, 4)
            del doc[at:at + n]
        elif doc:
            n = rng.randint(1, 8)
            doc[at:at] = doc[at:at + n]
    return "".join(doc)


def main():
    crates, ref = sys.argv[1], sys.argv[2]
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    count = int(sys.argv[4]) if len(sys.argv) > 4 else 2000
    files = sys.argv[5:]
    docs = upstream_inputs(crates) + TABLES + gleam_files(ref)
    for path in files:
        try:
            text = open(path, encoding="utf-8").read()
        except (UnicodeDecodeError, OSError):
            continue
        if len(text) <= MAX_SIZE:
            docs.append(text)
    rng = random.Random(seed)
    bases = list(docs)
    for _ in range(count):
        docs.append(mutate(rng, rng.choice(bases)))
    for doc in docs:
        print(doc.encode("utf-8").hex())


main()
