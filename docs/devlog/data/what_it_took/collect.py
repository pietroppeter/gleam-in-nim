"""Writes repo.json, the numbers of the post *What it took*, from this repository's history
and data files at the commit it runs on, and prs.json from GitHub's REST API (needs `gh`).

    python3 docs/devlog/data/what_it_took/collect.py [--no-github]
"""
import json, os, subprocess, sys, collections, datetime as dt

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.abspath(os.path.join(here, "..", "..", "..", ".."))
os.chdir(root)

def git(*args):
    return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout

def lines(paths, exts=(".nim", ".nims")):
    files = [f for f in git("ls-files", *paths).split("\n") if f.endswith(exts)]
    total = code = 0
    for f in files:
        with open(f, encoding="utf8", errors="replace") as h:
            ls = h.read().split("\n")
        total += len(ls)
        code += sum(1 for l in ls if l.strip() and not l.strip().startswith("#"))
    return {"files": len(files), "lines": total, "code": code}

out = {"head": git("rev-parse", "--short", "HEAD").strip()}

# commits on main, by day (UTC) and by clock hour
stamps = git("log", "--format=%ct %an", "HEAD").strip().split("\n")
days = collections.Counter(); hours = collections.defaultdict(set); authors = collections.Counter()
for s in stamps:
    t, an = s.split(" ", 1)
    d = dt.datetime.fromtimestamp(int(t), dt.timezone.utc)
    days[d.strftime("%Y-%m-%d")] += 1
    hours[d.strftime("%Y-%m-%d")].add(d.hour)
    authors[an] += 1
out["commits"] = {"total": len(stamps),
                  "merges": int(git("rev-list", "--merges", "--count", "HEAD")),
                  "by_day": dict(sorted(days.items())),
                  "hours_by_day": {k: len(v) for k, v in sorted(hours.items())},
                  "authors": dict(authors)}
# the commits a person wrote by hand: neither a merge nor a squash of a pull request
hand = [l for l in git("log", "--no-merges", "--author=Pietro", "--format=%s", "HEAD").split("\n")
        if l and "(#" not in l]
out["commits"]["by_hand"] = hand
trailers = collections.Counter(l.split("<")[0].replace("Co-Authored-By:", "").strip()
                               for l in git("log", "--format=%b", "HEAD").split("\n")
                               if l.startswith("Co-Authored-By: Claude"))
out["commits"]["model_trailers"] = dict(trailers)

stat = git("log", "--first-parent", "--shortstat", "--format=", "HEAD")
add = sum(int(w.split()[0]) for l in stat.split("\n") for w in l.split(",") if "insertion" in w)
out["insertions_first_parent"] = add

out["nim"] = {d: lines([d]) for d in ["src", "tests", "tools", "docs"]}
cov = json.load(open("docs/data/coverage.json"))["modules"]
out["rust"] = {"code": sum(m["rust_code"] for m in cov), "tests": sum(m["rust_tests"] for m in cov),
               "modules": len(cov)}
posts = [f for f in os.listdir("docs/devlog") if f.endswith(".nim")]
kinds = collections.Counter(); pdays = collections.Counter()
for f in posts:
    with open(os.path.join("docs/devlog", f)) as h:
        first, second = h.readline(), h.readline()
    if not first.startswith("## devlog:"): continue
    pdays[" ".join(first.split("|")[0].split()[2:5])] += 1
    kinds[second.replace("## kind:", "").strip()] += 1
out["posts"] = {"total": sum(kinds.values()), "kinds": dict(kinds), "by_day": dict(pdays)}
out["decisions"] = len([f for f in os.listdir("docs/decisions") if f.endswith(".md") and f[:4].isdigit()])
ledger = json.load(open("docs/devlog/data/final_audit/ledger_part_five.json"))
out["upstream_tests"] = {"total": ledger["tests"], "replayed": ledger["replayed"]}
road = json.load(open("docs/data/roadmap.json"))
steps = [s for p in road["phases"] for s in p["steps"]]
out["roadmap"] = {"phases": len(road["phases"]), "steps": len(steps),
                  "done": sum(1 for s in steps if s.get("status") == "done"),
                  "milestones": len(road["milestones"]),
                  "open": [s["id"] for s in steps if s.get("status") != "done"]}
json.dump(out, open(os.path.join(here, "repo.json"), "w"), indent=1)

if "--no-github" not in sys.argv:
    prs = []
    for page in (1, 2, 3):
        got = json.loads(subprocess.run(["gh", "api", f"repos/pietroppeter/gleam-in-nim/pulls?state=all&per_page=100&page={page}"],
                                        capture_output=True, text=True, check=True).stdout)
        prs += [{"number": p["number"], "created": p["created_at"], "merged": p["merged_at"],
                 "state": p["state"], "title": p["title"]} for p in got]
        if len(got) < 100: break
    prs.sort(key=lambda p: p["number"])
    json.dump(prs, open(os.path.join(here, "prs.json"), "w"), indent=1)
print(json.dumps(out)[:600])
