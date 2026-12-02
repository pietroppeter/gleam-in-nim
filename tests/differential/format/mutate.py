#!/usr/bin/env python3
"""Real Gleam sources, made untidy: inputs for `tools/difftest.nim format`.

  python3 tests/differential/format/mutate.py OUT DIR [DIR ...]
  nim r tools/difftest.nim format --candidate:$PWD/build/gleamfmt --corpus:OUT --only:corpus_

Formatted code only shows a formatter how to leave things alone. Each .gleam
file under the DIRs gets up to three copies in OUT, each with one to three of
these done to it at random places: indentation removed, lines joined, lines
split after commas and brackets, trailing commas removed, trailing commas
added, empty lines added. A copy may no longer parse, or may mean something
else: that is fine, both formatters are given the same text and must agree on
it, a refusal included. The seed is fixed, so the copies are the same every run.
"""
import os
import random
import re
import sys

SKIP = (".git", "build", "node_modules", "target")


def no_comment(line):
    return "//" not in line


def dedent(text):
    return "\n".join(line.lstrip() for line in text.split("\n"))


STARTS = ("pub ", "fn ", "import ", "type ", "const ", "@", "let ", "use ", "assert ", "case ", "|>", "}")


def join(text):
    out = []
    for line in text.split("\n"):
        if (out and no_comment(out[-1]) and out[-1].strip() and line.strip() and no_comment(line)
                and random.random() < 0.6 and not line.lstrip().startswith(STARTS)):
            out[-1] = out[-1].rstrip() + " " + line.lstrip()
        else:
            out.append(line)
    return "\n".join(out)


def no_trailing_commas(text):
    return re.sub(r",(\s*\n\s*[\)\]\}>])",
                  lambda m: m.group(1) if random.random() < 0.7 else m.group(0), text)


def empty_lines(text):
    return "\n".join(line + ("\n\n" if random.random() < 0.08 else "") for line in text.split("\n"))


def split(text):
    out = []
    for line in text.split("\n"):
        if no_comment(line) and '"' not in line and random.random() < 0.5:
            line = re.sub(r"([,(\[{]) ?",
                          lambda m: m.group(1) + ("\n" if random.random() < 0.4
                                                  else " " if m.group(1) == "," else ""), line)
        out.append(line)
    return "\n".join(out)


def trailing_commas(text):
    return re.sub(r'([\w\)\]"])(\s*\n?\s*)([\)\]])',
                  lambda m: m.group(1) + "," + m.group(2) + m.group(3)
                  if random.random() < 0.25 else m.group(0), text)


MUTATIONS = [dedent, join, no_trailing_commas, empty_lines, split, trailing_commas]


def main():
    out, roots = sys.argv[1], sys.argv[2:]
    random.seed(2026)
    sources = []
    for root in roots:
        found = []
        for folder, dirs, files in os.walk(root):
            dirs[:] = [d for d in dirs if d not in SKIP]
            found += [os.path.join(folder, f) for f in files if f.endswith(".gleam")]
        sources += sorted(found)
    os.makedirs(out, exist_ok=True)
    written = 0
    for index, path in enumerate(sources):
        try:
            text = open(path, encoding="utf8").read()
        except UnicodeDecodeError:
            continue
        if len(text) > 60000:
            continue
        for copy in range(3):
            mutated = text
            for mutation in random.sample(MUTATIONS, random.randint(1, 3)):
                mutated = mutation(mutated)
            if mutated != text:
                with open(os.path.join(out, "m%05d_%d.gleam" % (index, copy)), "w", encoding="utf8") as f:
                    f.write(mutated)
                written += 1
    print(len(sources), "files,", written, "mutated copies in", out)


if __name__ == "__main__":
    main()
