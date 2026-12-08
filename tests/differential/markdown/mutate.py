#!/usr/bin/env python3
# Mutates documents to reach the corners of the parser:
#   mutate.py SEED N IN.bin OUT.bin
# Takes N documents of IN.bin (NUL separated) at random and changes each with a
# few random edits: inserting, deleting or repeating Markdown's special
# characters, line breaks and indentation.
import random, sys

seed, n, src, out = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3], sys.argv[4]
r = random.Random(seed)
docs = [d.decode("utf-8") for d in open(src, "rb").read().split(b"\0")]
special = list("*_~^`[]()<>!|\\$&#-:.'\"{}=+") + ["\n", "\n\n", "    ", "\t", "> ", "- ",
    "1. ", "```", "|---|", "[^a]", "[^a]: ", "&amp;", "&#x41;", "<div>", "</div>",
    "<!--", "-->", "$$", "[x] ", "\r\n", "é", "→", " "]
mutated = []
for _ in range(n):
    d = r.choice(docs)
    for _ in range(r.randint(1, 8)):
        i = r.randint(0, len(d))
        op = r.random()
        if op < 0.6:
            d = d[:i] + r.choice(special) + d[i:]
        elif op < 0.85:
            d = d[:i] + d[i + r.randint(1, 4):]
        else:
            d = d[:i] + d[i:i + 3] * r.randint(2, 4) + d[i + 3:]
    mutated.append(d.replace("\0", ""))
open(out, "wb").write(b"\0".join(d.encode("utf-8") for d in mutated))
