#!/usr/bin/env python3
"""How much does upstream's resolver change its mind?

  measure.py SEED COUNT RUNS [OUT.json]

Generates COUNT random universes, asks upstream as it is RUNS times and the
ordered driver twice, and prints (and writes as JSON) how often the answers
differ. Needs build.sh to have run, and nim on the path.
"""
import collections, json, os, subprocess, sys, tempfile

here = os.path.dirname(os.path.abspath(__file__))
seed, count, runs = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
work = tempfile.mkdtemp()
generator = os.path.join(work, "generate")
subprocess.run(["nim", "c", "--hints:off", "--verbosity:0", "-d:release", "-o:" + generator,
                os.path.join(here, "generate.nim")], check=True)
cases = subprocess.run([generator, str(seed), str(count)], check=True, capture_output=True).stdout

def ask(driver):
    out = subprocess.run([os.path.join(here, driver)], input=cases, check=True, capture_output=True).stdout
    return out.decode().splitlines()

asis = [ask("target-asis/release/dependency-driver") for _ in range(runs)]
ordered = [ask("target/release/dependency-driver") for _ in range(2)]

def kind(answer):
    if answer.startswith("ok"):
        return "ok"
    return "error"

result = collections.OrderedDict()
result["seed"], result["universes"], result["runs"] = seed, count, runs
result["solved"] = sum(1 for answer in ordered[0] if answer.startswith("ok"))
result["ordered_stable"] = ordered[0] == ordered[1]
one = changed_error = changed_versions = solved_or_not = ordered_in_asis = 0
example = {}
for i in range(count):
    answers = set(run[i] for run in asis)
    if ordered[0][i] in answers:
        ordered_in_asis += 1
    if len(answers) == 1:
        one += 1
        continue
    kinds = set(kind(a) for a in answers)
    if kinds == {"error"}:
        changed_error += 1; name = "another_error"
    elif kinds == {"ok"}:
        changed_versions += 1; name = "other_versions"
    else:
        solved_or_not += 1; name = "solved_or_not"
    if name not in example or len(cases.splitlines()[i]) < len(example[name]["universe"]):
        example[name] = {"universe": cases.splitlines()[i].decode(), "answers": sorted(answers)}
result["one_answer"] = one
result["another_error"] = changed_error
result["other_versions"] = changed_versions
result["solved_or_not"] = solved_or_not
result["ordered_answer_seen_as_is"] = ordered_in_asis
result["examples"] = example
summary = {k: v for k, v in result.items() if k != "examples"}
print(json.dumps(summary))
if len(sys.argv) > 4:
    json.dump(result, open(sys.argv[4], "w"), indent=1)
