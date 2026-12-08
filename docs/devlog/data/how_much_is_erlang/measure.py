#!/usr/bin/env python3
"""How much of a `gleam build --target erlang` is the Erlang compiler?

For each package, builds it from clean with the reference `gleam` and with the
port's `gleamc build`, and times the whole build and, through `escript` (a
stand-in found first on the PATH, which runs the real escript and logs when
each request goes in and its answer comes out), the part spent in the BEAM
compiler. Writes one JSON object per build to measure.jsonl.

  python3 measure.py [--reps N] [--corpus] [--only PACKAGE]

With --only, measures that corpus package again and replaces its rows.

Needs: the reference binary ($GLEAM_BIN), build/gleamc (nim c -d:release
-o:build/gleamc tools/gleamc.nim), Erlang/OTP 27+ on the PATH, and the suites
prepared by `tools/porttests.nim all --target erlang` (build/porttests/erlang);
with --corpus also the corpus and its goldens (tools/corpus.nim fetch,
tools/golden.nim run). Run it on a quiet machine: builds run one at a time.
"""
import json, os, shutil, statistics, subprocess, sys, tempfile, time

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.abspath(os.path.join(here, "..", "..", "..", ".."))
reference = os.environ.get("GLEAM_BIN") or shutil.which("gleam")
port = os.path.join(root, "build", "gleamc")
real_escript = shutil.which("escript")
reps = int(sys.argv[sys.argv.index("--reps") + 1]) if "--reps" in sys.argv else 3

def build(compiler, cwd):
    log = tempfile.NamedTemporaryFile(delete=False, suffix=".log").name
    env = dict(os.environ, REAL_ESCRIPT=real_escript, BEAMSHARE_LOG=log,
               PATH=here + os.pathsep + os.environ["PATH"])
    shutil.rmtree(os.path.join(cwd, "build", "dev"), ignore_errors=True)
    command = [reference, "build", "--target", "erlang"] if compiler == "reference" else \
              [port, "build", "--target", "erlang", "--no-print-progress"]
    start = time.monotonic()
    done = subprocess.run(command, cwd=cwd, env=env, capture_output=True)
    total = time.monotonic() - start
    erlang, modules, requests, sent, first = 0.0, 0, 0, None, None
    spawn = exit_ = None
    for line in open(log):
        kind, stamp, *rest = line.split()
        stamp = float(stamp)
        if kind == "spawn": spawn = stamp
        elif kind == "request":
            sent = stamp; requests += 1; modules += int(rest[0])
            first = first or stamp
        elif kind == "answer": erlang += stamp - sent
        elif kind == "exit": exit_ = stamp
    os.unlink(log)
    return {"ok": done.returncode == 0, "total": round(total, 4), "erlang": round(erlang, 4),
            "startup": round(first - spawn, 4) if first and spawn else 0.0,
            "requests": requests, "modules": modules}

def measure(name, cwd, n):
    for compiler in ["reference", "port"]:
        runs = [build(compiler, cwd) for _ in range(n)]
        ok = all(r["ok"] for r in runs)
        row = {"package": name, "compiler": compiler, "ok": ok, "reps": n,
               "requests": runs[0]["requests"], "modules": runs[0]["modules"]}
        for key in ["total", "erlang", "startup"]:
            row[key] = round(statistics.median(r[key] for r in runs), 4)
        print(json.dumps(row), flush=True)
        if only:
            rows[:] = [r if (r["package"], r["compiler"]) != (name, compiler) else row for r in rows]
        else:
            out.write(json.dumps(row) + "\n"); out.flush()

only = sys.argv[sys.argv.index("--only") + 1] if "--only" in sys.argv else None
results = os.path.join(here, "measure.jsonl")
if only:
    rows = [json.loads(line) for line in open(results)]
    out = None
else:
    out = open(results, "w")
# The BEAM compiler's own start: the escript with nothing to do (it compiles
# itself, `-mode(compile)`, then reads end of file and stops).
escript_source = os.path.join(os.environ.get("GLEAM_REF", os.path.join(root, "reference", "gleam")),
                              "compiler-cli", "templates", "gleam@@compile.erl")
boots = []
for _ in range(0 if only else 9):
    start = time.monotonic()
    subprocess.run([real_escript, escript_source], stdin=subprocess.DEVNULL, capture_output=True)
    boots.append(time.monotonic() - start)
row = {"package": "(boot)", "compiler": "escript", "ok": True, "reps": 9,
       "total": round(statistics.median(boots), 4) if boots else 0.0}
if not only:
    print(json.dumps(row)); out.write(json.dumps(row) + "\n")
    for suite in ["stdlib", "language"]:
        measure(suite, os.path.join(root, "build", "porttests", "erlang", suite), max(reps, 5))

def top_level_only(source):
    # Leave out the package's own build folder and git, not every folder named
    # dev (lustre has src/lustre/dev and a dev/ of its own).
    return lambda folder, names: [n for n in names if folder == source and n in ("build", ".git")]

if "--corpus" in sys.argv or only:
    golden = json.load(open(os.path.join(root, "corpus", "golden.json")))
    work = os.path.join(root, "build", "beamshare")
    for repo, packages in sorted(golden["sources"].items()):
        for package in packages:
            if package["erlang"]["build"] != "ok": continue
            name = repo + ("" if package["path"] == "." else "/" + package["path"])
            if only and name != only: continue
            key = repo.replace("/", "__")
            path = package["path"]
            source = os.path.join(root, ".corpus-cache", key, path)
            gold = os.path.join(root, ".corpus-cache", "golden", key, "_root" if path == "." else path)
            manifest = os.path.join(gold, "manifest.toml")
            if not os.path.exists(manifest) or 'source = "local"' in open(manifest).read():
                continue  # path dependencies live outside the package's folder
            dest = os.path.join(work, key + "__" + path.replace("/", "_"))
            shutil.rmtree(dest, ignore_errors=True)
            shutil.copytree(source, dest, ignore=top_level_only(source))
            shutil.copy(manifest, os.path.join(dest, "manifest.toml"))
            measure(name, dest, reps)
            shutil.rmtree(dest, ignore_errors=True)

if only:
    with open(results, "w") as out:
        for row in rows: out.write(json.dumps(row) + "\n")
