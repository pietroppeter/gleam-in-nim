"""Does the reference `gleam` print the crate's error, as it is, for a broken gleam.toml?

    python3 gleam_errors.py CASES EXPECTED_DE GLEAM [LIMIT]

For every document of CASES that the crate toml cannot parse (field F of EXPECTED_DE, written by
the Rust driver in its `de` mode), write it as the gleam.toml of an empty project, run
`GLEAM build`, and compare what follows "The error message from the file IO library was:" with
the crate's `Display` of the error. The Nim port prints the same `Display` (tests/test_toml.nim),
so agreement here means the port can print what gleam prints.
"""
import os
import subprocess
import sys
import tempfile

MARK = "The error message from the file IO library was:\n\n    "


def unesc(s):
    out, i = [], 0
    while i < len(s):
        if s[i] == "\\":
            out.append({"\\": "\\", "n": "\n", "r": "\r", "t": "\t", "p": "|"}[s[i + 1]])
            i += 2
        else:
            out.append(s[i])
            i += 1
    return "".join(out)


def main():
    cases = open(sys.argv[1]).read().splitlines()
    expected = open(sys.argv[2], encoding="utf-8", errors="surrogateescape").read().split("\n")
    gleam = sys.argv[3]
    limit = int(sys.argv[4]) if len(sys.argv) > 4 else 10**9
    checked = same = 0
    with tempfile.TemporaryDirectory() as work:
        for hexdoc, line in zip(cases, expected):
            first = line.split("\tF ", 1)[1] if "\tF " in line else "ok"
            if first == "ok":
                continue
            if checked >= limit:
                break
            doc = bytes.fromhex(hexdoc)
            if b"\r" in doc:
                continue  # the terminal output cannot tell \r apart; covered by the Rust check
            with open(os.path.join(work, "gleam.toml"), "wb") as f:
                f.write(doc)
            run = subprocess.run([gleam, "build"], cwd=work, capture_output=True)
            out = (run.stdout + run.stderr).decode("utf-8", "surrogateescape")
            checked += 1
            got = out.split(MARK, 1)[1] if MARK in out else out
            want = unesc(first) + "\n\n"  # gleam ends the diagnostic with two newlines
            if got == want:
                same += 1
            elif checked - same <= 3:
                print("ERROR gleam_errors: " + repr(doc.decode("utf-8", "replace")))
                print("  gleam: " + repr(got))
                print("  crate: " + repr(want))
    print(f"gleam errors: {same} of {checked} broken gleam.toml files printed as the crate renders them")
    if same != checked:
        sys.exit(1)


main()
