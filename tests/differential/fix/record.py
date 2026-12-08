"""Record `gleam fix` on small projects, for tests/test_fix.nim, or check a port.

  python3 record.py record GLEAM OUT.jsonl
  python3 record.py check PORT GOLDEN.jsonl

Each case is a project with no dependencies: a gleam.toml and one module. The
command runs in it; the record holds the exit code, standard output and error
(the build's timing written as 0.00s) and gleam.toml afterwards. `check` runs
the port on the same cases and prints the ones that differ.
"""

import json, os, re, subprocess, sys, tempfile

# A module using features of several versions: label shorthand (1.4),
# `assert` on a Bool (1.11), string concatenation in a guard (1.15).
NEW = '''pub fn main() {
  let x = 1
  assert x == 1
  case "a" {
    s if s <> "b" == "ab" -> Nil
    _ -> Nil
  }
  wibble(x:)
}

fn wibble(x x: Int) { x }
'''
SHORTHAND = '''pub fn main() { wibble(x: 1) |> wobble }
fn wibble(x x: Int) { x }
fn wobble(x: Int) { let x = x  wibble(x:) }
'''
OLD = '''pub fn main() { 1 + 1 }
'''
BROKEN = '''pub fn main() { 1 + "a" }
'''

JS = 'target = "javascript"\n'

CASES = [
    ("raised", 'name = "p"\nversion = "1.0.0"\n' + JS + 'gleam = ">= 1.0.0"\n', NEW),
    ("raised, comment dropped", 'name = "p"\nversion = "1.0.0"\n' + JS + 'gleam = ">= 1.0.0" # old\n\n[dependencies]\n', NEW),
    ("key spacing kept", '# top\nname = "p"\ngleam="~> 1.0"\n' + JS + 'version = "1.0.0"\n', NEW),
    ("key spacing kept 2", 'name = "p"\n  gleam   =   ">= 1.0.0"   \n' + JS, NEW),
    ("quoted key", 'name = "p"\n"gleam" = ">= 1.0.0"\n' + JS, NEW),
    ("literal string", "name = 'p'\ngleam = '>= 1.0.0'\n" + JS, NEW),
    ("no newline at end", 'name = "p"\n' + JS + 'gleam = ">= 1.0.0"', NEW),
    ("crlf", 'name = "p"\r\ngleam = ">= 1.0.0"\r\n' + JS.replace("\n", "\r\n"), NEW),
    ("crlf with comments", '# top\r\nname = "p"\r\n\r\ngleam = ">= 1.0.0"\r\n' + 'target = "javascript" # js\r\n# mid\r\n[dependencies]\r\n\r\n[javascript]\r\nruntime = "node"', NEW),
    ("shorthand only", 'name = "p"\n' + JS + 'gleam = ">= 1.0.0"\n', SHORTHAND),
    ("range", 'name = "p"\n' + JS + 'gleam = ">= 1.0.0 and < 2.0.0"\n', NEW),
    ("already enough", 'name = "p"\n' + JS + 'gleam = ">= 1.15.0"\n', NEW),
    ("no requirement", 'name = "p"\n' + JS, NEW),
    ("nothing new", 'name = "p"\n' + JS + 'gleam = ">= 1.0.0"\n', OLD),
    ("tables after", 'name = "p"\ngleam = ">= 1.0.0"\n' + JS + '\n[dependencies]\n\n[dev_dependencies]\n\n[javascript]\nruntime = "node"\n', NEW),
    ("type error", 'name = "p"\n' + JS + 'gleam = ">= 1.0.0"\n', BROKEN),
    ("bad toml", 'name = "p"\n' + JS + 'gleam = >= 1.0.0\n', NEW),
    ("erlang target", 'name = "p"\ngleam = ">= 1.0.0"\n', NEW),
]


def normalise(text, root):
    text = text.replace(root, "$TMP")
    return re.sub(r"in \d+\.\d+s", "in 0.00s", text)


def play(binary, toml, code):
    with tempfile.TemporaryDirectory() as tmp:
        root = os.path.realpath(tmp)
        os.makedirs(os.path.join(root, "src"))
        open(os.path.join(root, "gleam.toml"), "w", newline="").write(toml)
        open(os.path.join(root, "src", "p.gleam"), "w").write(code)
        env = dict(os.environ, NO_COLOR="1")
        env["PATH"] = ":".join(d for d in env["PATH"].split(":")
                               if not os.path.exists(os.path.join(d, "escript")))
        p = subprocess.run([binary, "fix"], cwd=root, capture_output=True, text=True, env=env)
        after = open(os.path.join(root, "gleam.toml"), newline="").read()
        return {"exit": p.returncode, "stdout": normalise(p.stdout, root),
                "stderr": normalise(p.stderr, root), "toml": after}


def main():
    mode, binary, path = sys.argv[1], os.path.abspath(sys.argv[2]), sys.argv[3]
    if mode == "record":
        with open(path, "w") as f:
            for label, toml, code in CASES:
                r = dict(play(binary, toml, code), label=label, before=toml, code=code)
                f.write(json.dumps(r, sort_keys=True) + "\n")
                print("%-26s exit %d" % (label, r["exit"]))
    else:
        same = total = 0
        for line in open(path):
            want = json.loads(line)
            got = play(binary, want["before"], want["code"])
            total += 1
            diff = [k for k in ("exit", "stdout", "stderr", "toml") if got[k] != want[k]]
            if diff:
                print("ERROR %s: %s" % (want["label"], ", ".join(diff)))
                for k in diff:
                    print("  got  %s: %r\n  want %s: %r" % (k, got[k], k, want[k]))
            else:
                same += 1
        print("%d of %d cases identical" % (same, total))


if __name__ == "__main__":
    main()
