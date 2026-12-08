"""Record `gleam new` on many cases, for tests/test_new.nim.

  python3 record.py GLEAM OUT.jsonl

Each case runs the given binary in a fresh temporary directory (its path is
written as $TMP in the record), maybe after creating some files, with an answer
on standard input for the question about an invalid name. The record holds the
options, the exit code, standard output and error, whether `.git` exists, and
every other file the command wrote, with its contents.
"""

import json, os, subprocess, sys, tempfile

CASES = [
    # (label, options, answer, files made first)
    ("default", {"root": "my_project"}, "", []),
    ("javascript", {"root": "my_project", "template": "javascript"}, "", []),
    ("JavaScript upper case", {"root": "my_project", "template": "JavaScript"}, "", []),
    ("skip git", {"root": "my_project", "skip_git": True}, "", []),
    ("skip github", {"root": "my_project", "skip_github": True}, "", []),
    ("skip both", {"root": "my_project", "skip_git": True, "skip_github": True}, "", []),
    ("name given", {"root": "folder", "name": "other_name"}, "", []),
    ("nested root", {"root": "a/b/c_project"}, "", []),
    ("dot root", {"root": ".", "cwd": "dot_project"}, "", []),
    ("trailing slash", {"root": "slash_project/"}, "", []),
    ("dashes in name", {"root": "my-project"}, "n", []),
    ("dashes accepted", {"root": "my-project"}, "y", []),
    ("upper case accepted", {"root": "MyProject"}, "yes", []),
    ("gleam prefix accepted", {"root": "gleam_thing"}, "Y", []),
    ("gleam prefix refused", {"root": "gleam_thing"}, "no", []),
    ("gleam_ only", {"root": "gleam_"}, "y", []),
    ("gleam", {"root": "gleam"}, "y", []),
    ("erlang word", {"root": "receive"}, "y", []),
    ("erlang module", {"root": "lists"}, "y", []),
    ("gleam keyword", {"root": "assert"}, "y", []),
    ("only dashes", {"root": "-------"}, "y", []),
    ("leading underscore", {"root": "_project"}, "y", []),
    ("name option invalid", {"root": "projec", "name": "-"}, "y", []),
    ("name option suggested", {"root": "keep_folder", "name": "Bad-Name"}, "y", []),
    ("name with spaces", {"root": "spaced", "name": "  fine_name  "}, "", []),
    ("nested suggested", {"root": "deep/Bad-Folder"}, "y", []),
    ("existing empty dir", {"root": "my_project"}, "", [("my_project/",)]),
    ("existing readme", {"root": "my_project", "skip_git": True}, "", [("my_project/README.md", "")]),
    ("existing two files", {"root": "my_project", "skip_git": True},
     "", [("my_project/README.md", ""), ("my_project/gleam.toml", "x")]),
    ("existing other file", {"root": "my_project", "skip_git": True},
     "", [("my_project/notes.md", "keep me")]),
    ("existing gitignore skipped", {"root": "my_project", "skip_git": True},
     "", [("my_project/.gitignore", "mine")]),
    ("existing gitignore", {"root": "my_project"}, "", [("my_project/.gitignore", "mine")]),
    ("existing ci", {"root": "my_project"}, "",
     [("my_project/.github/workflows/test.yml", "ci")]),
    ("existing src module", {"root": "my_project"}, "", [("my_project/src/my_project.gleam", "")]),
]


def args_of(o):
    a = ["new"] + (["--"] if o["root"].startswith("-") else []) + [o["root"]]
    if "name" in o: a += ["--name", o["name"]]
    if "template" in o: a += ["--template", o["template"]]
    if o.get("skip_git"): a.append("--skip-git")
    if o.get("skip_github"): a.append("--skip-github")
    return a


def tree(root):
    files = {}
    for dirpath, dirnames, filenames in os.walk(root):
        if ".git" in dirnames and os.path.isdir(os.path.join(dirpath, ".git", "objects")):
            dirnames.remove(".git")
            files[os.path.relpath(os.path.join(dirpath, ".git"), root) + "/"] = None
        for d in dirnames:
            files[os.path.relpath(os.path.join(dirpath, d), root) + "/"] = None
        for f in filenames:
            p = os.path.join(dirpath, f)
            files[os.path.relpath(p, root)] = open(p, encoding="utf-8").read()
    return dict(sorted(files.items()))


def main():
    gleam, out = os.path.abspath(sys.argv[1]), sys.argv[2]
    with open(out, "w") as f:
        for label, options, answer, made in CASES:
            with tempfile.TemporaryDirectory() as tmp:
                tmp = os.path.realpath(tmp)
                for m in made:
                    path = os.path.join(tmp, m[0])
                    if m[0].endswith("/"):
                        os.makedirs(path, exist_ok=True)
                    else:
                        os.makedirs(os.path.dirname(path), exist_ok=True)
                        open(path, "w").write(m[1])
                cwd = os.path.join(tmp, options.get("cwd", ""))
                os.makedirs(cwd, exist_ok=True)
                env = dict(os.environ, NO_COLOR="1")
                p = subprocess.run([gleam] + args_of(options), cwd=cwd, input=answer + "\n",
                                   capture_output=True, text=True, env=env)
                record = {"label": label, "options": options, "answer": answer,
                          "made": [list(m) for m in made], "exit": p.returncode,
                          "stdout": p.stdout.replace(tmp, "$TMP"),
                          "stderr": p.stderr.replace(tmp, "$TMP"), "files": tree(tmp)}
                f.write(json.dumps(record, sort_keys=True) + "\n")
                print("%-28s exit %d, %d files" % (label, p.returncode, len(record["files"])))


if __name__ == "__main__":
    main()
