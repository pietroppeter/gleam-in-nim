#!/usr/bin/env python3
"""The last commands of compiler-cli, run by the reference and the port.

    python3 tests/differential/oddsends/run.py REFERENCE PORT [OUT.json]

Needs Erlang/OTP 27 or later on the PATH (Gleam 1.19.2's Erlang uses string
sigils). Each case runs in a fresh copy of a tiny project, once per compiler;
stdout, stderr (timings and the temporary project path taken out) and the exit
code must match.

- `gleam shell`, with Erlang code typed on its standard input;
- `gleam shell` when `erl` is missing (only `escript` on the PATH);
- `gleam docs build --open`, with a stand-in `xdg-open` that logs what it is
  asked to open, and with no `xdg-open` at all;
- a compiler bug: a doc comment that makes pulldown-cmark panic in
  `gleam docs build`; the message must match but for the panic's location
  and text, which name Rust's and Nim's sources.
"""
import json, os, re, shutil, stat, subprocess, sys, tempfile, time

reference, port = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
out = sys.argv[3] if len(sys.argv) > 3 else None
erl = shutil.which("erl")
if not erl:
    sys.exit("ERROR erl is not on the PATH")
otp_bin = os.path.dirname(os.path.realpath(erl))
work = tempfile.mkdtemp()
base_path = "/usr/local/bin:/usr/bin:/bin"

GLEAM_TOML = 'name = "shelltest"\nversion = "1.0.0"\n\n[dependencies]\n\n[dev-dependencies]\n'
PLAIN = "pub fn answer() {\n  40 + 2\n}\n"
CRASH = "/// >=\n/// o\n/// > {}\n/// >=\npub fn wibble() { 1 }\n"
SHELL_INPUT = ('shelltest:answer().\n'
               'io:format("~p~n", [[P || P <- code:get_path(), string:find(P, "build") =/= nomatch]]).\n'
               'halt().\n')


def stub(directory, name, body):
    os.makedirs(directory, exist_ok=True)
    path = os.path.join(directory, name)
    with open(path, "w") as f:
        f.write("#!/bin/sh\n" + body)
    os.chmod(path, os.stat(path).st_mode | stat.S_IEXEC)


only_escript = os.path.join(work, "only-escript")
stub(only_escript, "escript", f'exec {otp_bin}/escript "$@"\n')
opener = os.path.join(work, "opener")
stub(opener, "xdg-open", f'echo "$@" >> {work}/opened.log\n')

CASES = [
    ("shell", PLAIN, ["shell"], SHELL_INPUT, f"{otp_bin}:{base_path}"),
    ("shell, no erl", PLAIN, ["shell"], "", f"{only_escript}:{base_path}"),
    ("docs build --open", PLAIN, ["docs", "build", "--open"], "", f"{opener}:{otp_bin}:{base_path}"),
    ("docs build --open, no xdg-open", PLAIN, ["docs", "build", "--open"], "", f"{otp_bin}:{base_path}"),
    ("a compiler bug", CRASH, ["docs", "build"], "", f"{otp_bin}:{base_path}"),
]


def normalise(text, project):
    text = text.replace(project, "<project>")
    text = re.sub(r"(Compiled|Checked) in [0-9.]+m?s", r"\1 in <time>", text)
    text = re.sub(r"Panic: .*\n(\t.*\n)?", "Panic: <where and what>\n", text)
    return text


def run(binary, label, source, args, stdin, path):
    project = os.path.join(work, label)
    shutil.rmtree(project, ignore_errors=True)
    os.makedirs(os.path.join(project, "src"))
    with open(os.path.join(project, "gleam.toml"), "w") as f:
        f.write(GLEAM_TOML)
    with open(os.path.join(project, "src", "shelltest.gleam"), "w") as f:
        f.write(source)
    log = os.path.join(work, "opened.log")
    if os.path.exists(log):
        os.remove(log)
    env = {**os.environ, "PATH": path, "HOME": work}
    env.pop("BROWSER", None)
    p = subprocess.run([binary] + args, cwd=project, input=stdin, capture_output=True,
                       text=True, env=env, timeout=120)
    time.sleep(0.5)  # xdg-open is not waited for
    opened = open(log).read() if os.path.exists(log) else ""
    return {"exit": p.returncode, "stdout": normalise(p.stdout, project),
            "stderr": normalise(p.stderr, project), "opened": normalise(opened, project)}


results, same = [], 0
for name, source, args, stdin, path in CASES:
    runs = {label: run(binary, label, source, args, stdin, path)
            for label, binary in (("reference", reference), ("port", port))}
    differences = [k for k in runs["reference"] if runs["reference"][k] != runs["port"][k]]
    for k in differences:
        print(f"ERROR {name}: differs in {k}\n  reference: {runs['reference'][k]!r}\n"
              f"  port:      {runs['port'][k]!r}")
    same += not differences
    results.append({"case": name, "args": args, "same": not differences,
                    "exit": runs["reference"]["exit"], "stderr": runs["reference"]["stderr"],
                    "opened": runs["reference"]["opened"]})
print(f"{same} of {len(CASES)} cases identical")
if out:
    with open(out, "w") as f:
        json.dump({"cases": results, "same": same, "total": len(CASES)}, f, indent=1)
shutil.rmtree(work, ignore_errors=True)
sys.exit(0 if same == len(CASES) else 1)
