"""The sessions of drive.py on a few projects, with port builds of each step.

  python3 speed.py REFERENCE OUT.json LIMIT NAME=PORT ... -- PROJECT ...

OUT.json gets the seconds of each session (LIMIT names asked, as in drive.py),
by build ("reference" too) and project. The builds of this post: "before"
(main after the server was merged), "view" (the view made once per compile),
"module" (LspModule a ref object), "interfaces" (no copies of interfaces in the
type checker and the server, nor of anonymous functions in the parser).
"""

import json, os, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))

args = sys.argv[1:]
reference, out, limit = os.path.abspath(args[0]), args[1], args[2]
cut = args.index("--")
builds = [a.split("=", 1) for a in args[3:cut]]
projects = args[cut + 1:]
result = {"reference": {}}
for name, port in builds:
    result[name] = {}
    with tempfile.TemporaryDirectory() as tmp:
        o = os.path.join(tmp, "out.json")
        subprocess.run([sys.executable, os.path.join(HERE, "drive.py"), reference,
                        os.path.abspath(port), o, limit] + projects, check=True)
        for p in json.load(open(o)):
            assert p["identical"] == p["requests"], p["project"]
            result[name][p["project"]] = p["seconds"]["port"]
            result["reference"].setdefault(p["project"], p["seconds"]["reference"])
with open(out, "w") as f:
    json.dump(result, f, indent=1, sort_keys=True)
