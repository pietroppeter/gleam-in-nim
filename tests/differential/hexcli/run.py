"""Differential test of the Hex commands: `gleam publish`, `gleam docs
publish|remove`, `gleam hex retire|unretire|revert|owner|authenticate`.

Every scenario runs twice, once with the reference `gleam` and once with the
port's `gleamc`, each in a fresh home and project, against the fake Hex of
fake_hex.py (no request leaves the machine: no real publish, no real key).
The two runs must agree on: the exit code, what is printed, the requests
Hex receives (method, path, the headers that matter, the body), and the
credentials file left behind (with the encrypted token, which is random,
checked by decrypting it instead). A scenario that needs a terminal (the
local password, the core team's password) runs in a pseudo-terminal and
answers each prompt when it appears.

Then the credentials each compiler stored are read by the other.

  python3 tests/differential/hexcli/run.py REFERENCE PORT [OUT.json] [--only NAME]
"""
import gzip
import hashlib
import io
import json
import os
import signal
import pty
import re
import select
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fake_hex  # noqa: E402
from fake_hex import State, json_answer  # noqa: E402

README = "# wibble\n\nA package of the hexcli test, never published.\n"
MODULE = """//// A module with a few definitions, so it is not a name squat.

/// Adds one.
pub fn add_one(x: Int) -> Int {
  x + 1
}

/// Adds two.
pub fn add_two(x: Int) -> Int {
  add_one(add_one(x))
}

pub type Wibble {
  Wibble(Int)
}
"""


def project(root, name="wibble", version="1.0.0", extra=""):
    os.makedirs(os.path.join(root, "src"), exist_ok=True)
    with open(os.path.join(root, "gleam.toml"), "w") as f:
        f.write(f'name = "{name}"\nversion = "{version}"\ntarget = "javascript"\n'
                f'description = "A package of the hexcli test"\nlicences = ["Apache-2.0"]\n'
                f'{extra}')
    with open(os.path.join(root, "README.md"), "w") as f:
        f.write(README)
    with open(os.path.join(root, "src", name + ".gleam"), "w") as f:
        f.write(MODULE)
    # The tarball keeps each file's modification time: the same for both runs.
    for directory, _, files in os.walk(root):
        for file in files:
            os.utime(os.path.join(directory, file), (1765000000, 1765000000))


# --- answers of the fake Hex -------------------------------------------------------

def routes(table):
    """An answer function from a table of (method, path regex) -> answer, where
    an answer is (status, json) or a list of them, given out in order."""
    table = [(m, re.compile(p), a if isinstance(a, list) else [a]) for (m, p), a in table.items()]
    used = {}

    def answer(method, host, path, headers, body):
        for m, p, answers in table:
            if m == method and p.fullmatch(path):
                i = used.get((m, p.pattern), 0)
                used[(m, p.pattern)] = i + 1
                status, value = answers[min(i, len(answers) - 1)]
                if value is None:
                    return status, [], b""
                if isinstance(value, bytes):
                    return status, [], value
                return json_answer(status, value)
        if host == "github.com":
            return 200, [], b"a repository"
        return 404, [], b"not in this scenario"
    return answer


DEVICE = (200, {"device_code": "dev-code", "user_code": "ABCD-1234",
                "verification_uri": "https://hex.pm/login/device",
                "verification_uri_complete": "https://hex.pm/login/device?code=ABCD-1234",
                "expires_in": 600, "interval": 0})
TOKENS = (200, {"access_token": "access-1", "refresh_token": "refresh-1",
                "expires_in": 3600, "token_type": "bearer"})
TOKENS2 = (200, {"access_token": "access-2", "refresh_token": "refresh-2",
                 "expires_in": 3600, "token_type": "bearer"})
PENDING = (400, {"error": "authorization_pending"})
SLOW = (400, {"error": "slow_down"})
OAUTH_FLOW = {("POST", "/api/oauth/device_authorization"): DEVICE,
              ("POST", "/api/oauth/token"): [PENDING, SLOW, TOKENS],
              ("GET", "/api/users/me"): (200, {"username": "lucy"})}

KEY = {"HEXPM_API_KEY": "  test-key-not-real\n"}
RETIRE = ["hex", "retire", "--package", "wibble", "--version", "1.0.0", "--reason", "security",
          "A message, with \"quotes\""]
UNRETIRE = ["hex", "unretire", "--package", "wibble", "--version", "1.0.0"]
RELEASE = "/api/packages/wibble/releases/1.0.0"

PROMPT_PASSWORD = "Local password (will not be printed as you type): "
PROMPT_OTP = "Enter your two-factor authentication code: "


def s(name, args, answers, env=None, stdin="", project_args=None, tty=None, before=None,
      after_credentials=True):
    return {"name": name, "args": args, "answers": answers, "env": env or {}, "stdin": stdin,
            "project": project_args, "tty": tty, "before": before}


SCENARIOS = [
    s("retire", RETIRE, {("POST", RELEASE + "/retire"): (204, None)}, KEY),
    s("retire, no message", RETIRE[:-1], {("POST", RELEASE + "/retire"): (204, None)}, KEY),
    s("retire, not found", RETIRE, {}, KEY),
    s("retire, rate limited", RETIRE, {("POST", RELEASE + "/retire"): (429, None)}, KEY),
    s("retire, bad key", RETIRE, {("POST", RELEASE + "/retire"): (401, None)}, KEY),
    s("retire, forbidden", RETIRE, {("POST", RELEASE + "/retire"): (403, None)}, KEY),
    s("retire, server error", RETIRE,
      {("POST", RELEASE + "/retire"): (500, b"\xff oops")}, KEY),
    s("unretire", UNRETIRE, {("DELETE", RELEASE + "/retire"): (204, None)}, KEY),
    s("unretire, not found", UNRETIRE, {}, KEY),
    s("revert, yes", ["hex", "revert", "--package", "wibble", "--version", "1.0.0"],
      {("DELETE", RELEASE): (204, None)}, KEY, stdin="y\n"),
    s("revert, no", ["hex", "revert", "--package", "wibble", "--version", "1.0.0"], {}, KEY,
      stdin="n\n"),
    s("revert, too late", ["hex", "revert", "--package", "wibble", "--version", "1.0.0"],
      {("DELETE", RELEASE): (422, {"errors": {"inserted_at":
        "can only delete a release up to one hour after publication"}})}, KEY, stdin="yes\n"),
    s("revert, the project's release", ["hex", "revert"],
      {("DELETE", RELEASE): (204, None)}, KEY, stdin="Y\n", project_args={}),
    s("revert, asks the version", ["hex", "revert", "--package", "wibble"],
      {("DELETE", RELEASE): (204, None)}, KEY, stdin="1.0.0\ny\n"),
    s("revert, a bad name", ["hex", "revert", "--package", "Wibble!", "--version", "1.0.0"],
      {}, KEY, stdin="y\n"),
    s("owner add", ["hex", "owner", "add", "--package", "wibble", "--user", "lucy@example.com",
                    "--level", "full"],
      {("PUT", "/api/packages/wibble/owners/lucy@example.com"): (204, None)}, KEY),
    s("owner add, default level", ["hex", "owner", "add", "--package", "wibble", "--user",
                                   "lucy"],
      {("PUT", "/api/packages/wibble/owners/lucy"): (204, None)}, KEY),
    s("owner transfer", ["hex", "owner", "transfer", "--package", "wibble", "--user", "lucy"],
      {("PUT", "/api/packages/wibble/owners/lucy"): (204, None)}, KEY, stdin="wibble\n"),
    s("owner transfer, no", ["hex", "owner", "transfer", "--package", "wibble", "--user", "lucy"],
      {}, KEY, stdin="wobble\n"),
    s("docs remove", ["docs", "remove", "--package", "wibble", "--version", "1.0.0"],
      {("DELETE", RELEASE + "/docs"): (204, None)}, KEY),
    s("docs remove, not found", ["docs", "remove", "--package", "wibble", "--version", "1.0.0"],
      {}, KEY),
    s("docs publish", ["docs", "publish"],
      {("POST", RELEASE + "/docs"): (201, {})}, KEY, project_args={}),
    s("docs publish, forbidden", ["docs", "publish"],
      {("POST", RELEASE + "/docs"): (403, {})}, KEY, project_args={}),
    s("publish", ["publish", "--yes"],
      {("POST", r"/api/publish\?replace=false"): (201, {}),
       ("POST", RELEASE + "/docs"): (201, {})}, KEY, project_args={}),
    s("publish, replace", ["publish", "--yes", "--replace"],
      {("POST", r"/api/publish\?replace=true"): (201, {}),
       ("POST", RELEASE + "/docs"): (201, {})}, KEY, project_args={}),
    s("publish, confirm", ["publish"],
      {("POST", r"/api/publish\?replace=false"): (201, {}),
       ("POST", RELEASE + "/docs"): (201, {})}, KEY, stdin="y\n", project_args={}),
    s("publish, declined", ["publish"], {}, KEY, stdin="n\n", project_args={}),
    s("publish, already published", ["publish", "--yes"],
      {("POST", r"/api/publish\?replace=false"): (422, {"errors": {"inserted_at":
        "must include the --replace flag to update an existing release"}})}, KEY,
      project_args={}),
    s("publish, someone else's", ["publish", "--yes"],
      {("POST", r"/api/publish\?replace=false"): (403, {})}, KEY, project_args={}),
    s("publish, version zero, agreed", ["publish", "--yes"],
      {("POST", r"/api/publish\?replace=false"): (201, {}),
       ("POST", "/api/packages/wibble/releases/0.3.0/docs"): (201, {})}, KEY,
      stdin="I am not using semantic versioning\n", project_args={"version": "0.3.0"}),
    s("publish, version zero, refused", ["publish", "--yes"], {}, KEY, stdin="no\n",
      project_args={"version": "0.3.0"}),
    s("publish, repository answers", ["publish", "--yes"],
      {("POST", r"/api/publish\?replace=false"): (201, {}),
       ("POST", RELEASE + "/docs"): (201, {})}, KEY,
      project_args={"extra": 'repository = { type = "github", user = "lucy", repo = "wibble" }\n'}),
    s("publish, repository missing, continue", ["publish"],
      {("POST", r"/api/publish\?replace=false"): (201, {}),
       ("POST", RELEASE + "/docs"): (201, {}),
       ("GET", "/lucy/wibble"): (404, None)}, KEY, stdin="y\ny\n",
      project_args={"extra": 'repository = { type = "github", user = "lucy", repo = "wibble" }\n'}),
    s("publish, repository missing, stop", ["publish"],
      {("GET", "/lucy/wibble"): (404, None)}, KEY, stdin="n\n",
      project_args={"extra": 'repository = { type = "github", user = "lucy", repo = "wibble" }\n'}),
    s("publish, core team name, no terminal", ["publish", "--yes"], {}, KEY,
      project_args={"name": "gleam_wibble"}),
    s("publish, core team name, wrong password", ["publish", "--yes"], {}, KEY,
      project_args={"name": "gleam_wibble"},
      tty=[("core team password to continue", "not it\r")]),
    s("authenticate, no terminal", ["hex", "authenticate"], OAUTH_FLOW, stdin="\n"),
    s("authenticate", ["hex", "authenticate"], OAUTH_FLOW,
      tty=[("Press Enter to open", "\r"), (PROMPT_PASSWORD, "short\r"),
           (PROMPT_PASSWORD, "pässwörd-1\r")]),
    s("authenticate, denied", ["hex", "authenticate"],
      {("POST", "/api/oauth/device_authorization"): DEVICE,
       ("POST", "/api/oauth/token"): [PENDING, (400, {"error": "access_denied"})]},
      tty=[("Press Enter to open", "\r")]),
    s("authenticate, replacing a legacy key", ["hex", "authenticate"],
      {**OAUTH_FLOW, **{("DELETE", "/api/keys/gleam-oldbox"): (204, None),
                          ("POST", "/api/oauth/revoke_by_hash"): (200, {})}},
      tty=[("Press Enter to open", "\r"), (PROMPT_PASSWORD, "password-2\r"),
           (PROMPT_OTP, "123456\r")],
      before="legacy"),
    s("retire, with the stored token", RETIRE,
      {("POST", "/api/oauth/token"): TOKENS2, ("POST", RELEASE + "/retire"): (204, None)},
      tty=[(PROMPT_PASSWORD, "pässwörd-1\r"), (PROMPT_OTP, "654321\r")], before="stored"),
    s("retire, wrong local password", RETIRE, {},
      tty=[(PROMPT_PASSWORD, "wrong-password\r")], before="stored"),
    s("retire, wrong two-factor code", RETIRE,
      {("POST", "/api/oauth/token"): TOKENS2,
       ("POST", RELEASE + "/retire"): (401, None)},
      tty=[(PROMPT_PASSWORD, "pässwörd-1\r"), (PROMPT_OTP, "000000\r")], before="stored"),
    s("retire, session revoked", RETIRE,
      {**OAUTH_FLOW, **{("POST", "/api/oauth/token"): [(400, {"error": "invalid_grant"}),
                                                          PENDING, TOKENS],
                          ("POST", RELEASE + "/retire"): (204, None),
                          ("POST", "/api/oauth/revoke_by_hash"): (200, {})}},
      tty=[(PROMPT_PASSWORD, "pässwörd-1\r"), ("Press Enter to open", "\r"),
           (PROMPT_PASSWORD, "password-3\r"), (PROMPT_OTP, "111111\r"),
           (PROMPT_OTP, "222222\r")],
      before="stored"),
    s("retire, broken credentials file", RETIRE, {}, before="broken"),
]

# The two-factor code is checked by Hex: answer 401 with the header for it.
TOTP_REJECTED = [("www-authenticate", 'Bearer realm="hex", error="invalid_totp"')]


# --- running --------------------------------------------------------------------------

def run_plain(binary, args, cwd, env, stdin):
    p = subprocess.run([binary, *args], cwd=cwd, env=env, input=stdin.encode(),
                       capture_output=True, timeout=300, start_new_session=True)
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def run_tty(binary, args, cwd, env, script):
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(cwd)
        os.execve(binary, [binary, *args], env)
    output = b""
    steps = list(script)
    deadline = time.time() + 60
    while True:
        if steps and steps[0][0].encode() in output:
            wait, send = steps.pop(0)
            # answer after the prompt, and only once the program reads
            output = output.replace(wait.encode(), b"<<" + wait.encode() + b">>", 1)
            time.sleep(0.2)
            os.write(fd, send.encode())
        r, _, _ = select.select([fd], [], [], 0.5)
        if r:
            try:
                data = os.read(fd, 65536)
            except OSError:
                break
            if not data:
                break
            output += data
        if time.time() > deadline:
            os.kill(pid, signal.SIGKILL)  # stuck at a prompt the script did not expect
            break
    _, status = os.waitpid(pid, 0)
    code = os.waitstatus_to_exitcode(status)
    return code, output.decode("utf-8", "replace").replace("<<", "").replace(">>", ""), ""


def describe_body(path, body):
    if not body:
        return ""
    if path.startswith("/api/publish") or path.endswith("/docs"):
        try:
            outer = tarfile.open(fileobj=io.BytesIO(gzip.decompress(body)
                                                    if body[:2] == b"\x1f\x8b" else body))
            names = []
            for member in outer.getmembers():
                data = outer.extractfile(member).read()
                if member.name.endswith(".html") or member.name.endswith(".js"):
                    # the docs carry the time they were rendered at
                    data = re.sub(rb"\d{10,}", b"<time>", data)
                names.append(f"{member.name} {oct(member.mode)} "
                             f"{hashlib.sha256(data).hexdigest()[:16]}")
            return {"sha256": hashlib.sha256(body).hexdigest()[:16] if path.startswith(
                "/api/publish") else "-", "entries": names}
        except Exception as error:  # noqa: BLE001
            return "not a tarball: " + str(error)
    try:
        return json.loads(body)
    except ValueError:
        return body.decode("latin-1")


KEPT_HEADERS = {"authorization", "x-hex-otp", "content-type", "accept", "content-encoding"}


def requests_seen(log):
    out = []
    for r in log:
        headers = sorted((k, v) for k, v in r["headers"] if k in KEPT_HEADERS)
        out.append({"request": f'{r["method"]} {r["host"]}{r["path"]}', "headers": headers,
                    "body": describe_body(r["path"], r["body"])})
    return out


AGE = re.compile(r'"""\n-----BEGIN AGE ENCRYPTED FILE-----\n(.*?)-----END AGE ENCRYPTED FILE-----\n"""',
                 re.S)


def credentials_seen(cache):
    path = os.path.join(cache, "gleam", "hex", "hexpm", "credentials.toml")
    legacy = os.path.join(cache, "gleam", "hex", "hexpm", "credentials")
    shown = {"legacy file": os.path.exists(legacy)}
    if os.path.exists(path):
        text = open(path).read()
        shown["credentials.toml"] = AGE.sub('"""\n<an age file>\n"""', text)
    return shown


def normalise(text, home, project_dir):
    text = text.replace(project_dir, "<project>").replace(home, "<home>")
    text = re.sub(r"in \d+\.\d+s", "in <time>", text)
    text = re.sub(r"Compiling \w+\r?\n", "", text)   # the order of compiling lines
    return text


def scenario_run(sc, binary, proxy, ca, work, label, stored=None):
    home = os.path.join(work, label, "home")
    cache = os.path.join(home, ".cache")
    os.makedirs(os.path.join(cache, "gleam", "hex", "hexpm"), exist_ok=True)
    project_dir = os.path.join(work, label, "project")
    os.makedirs(project_dir, exist_ok=True)
    if sc["project"] is not None:
        project(project_dir, **sc["project"])
    hexpm = os.path.join(cache, "gleam", "hex", "hexpm")
    if sc["before"] in ("stored", "legacy") and stored:
        shutil.copy(stored, os.path.join(hexpm, "credentials.toml"))
    if sc["before"] == "legacy":
        with open(os.path.join(hexpm, "credentials"), "w") as f:
            f.write("gleam-oldbox\nAAAA-an-old-encrypted-key\n")
    if sc["before"] == "broken":
        with open(os.path.join(hexpm, "credentials.toml"), "w") as f:
            f.write('[hexpm]\napi = "not a uri at all"\nrepository = "https://repo.hex.pm/"\n')
    env = {"PATH": os.environ["PATH"], "HOME": home, "XDG_CACHE_HOME": cache,
           "HTTPS_PROXY": proxy, "https_proxy": proxy, "SSL_CERT_FILE": ca,
           "GLEAM_CACERTS_PATH": ca, "BROWSER": "true", "TERM": "dumb", "LANG": "C.UTF-8",
           "HOSTNAME": "hexcli"}
    env.update(sc["env"])
    State.log = []
    answers = dict(sc["answers"])
    State.answer = routes(answers)
    if sc["name"] == "retire, wrong two-factor code":
        base = State.answer

        def answer(method, host, path, headers, body):
            status, h, b = base(method, host, path, headers, body)
            return status, (h + TOTP_REJECTED if status == 401 else h), b
        State.answer = answer
    if sc["tty"] is not None:
        code, out, err = run_tty(binary, sc["args"], project_dir, env, sc["tty"])
    else:
        code, out, err = run_plain(binary, sc["args"], project_dir, env, sc["stdin"])
    return {"exit": code, "stdout": normalise(out, home, project_dir),
            "stderr": normalise(err, home, project_dir), "requests": requests_seen(State.log),
            "credentials": credentials_seen(cache),
            "stored": os.path.join(hexpm, "credentials.toml")}


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    only = None
    if "--only" in sys.argv:
        only = sys.argv[sys.argv.index("--only") + 1]
        args.remove(only)
    reference, port = os.path.abspath(args[0]), os.path.abspath(args[1])
    out_json = args[2] if len(args) > 2 else None
    work = tempfile.mkdtemp(prefix="hexcli-")
    proxy, ca = fake_hex.start(work)
    results = []
    stored = {}
    same = 0
    for i, sc in enumerate(SCENARIOS):
        # the stored credentials come from the authenticate scenario
        if only and not (re.fullmatch(only, sc["name"]) or sc["name"] == "authenticate"):
            continue
        runs = {}
        for label, binary in (("reference", reference), ("port", port)):
            runs[label] = scenario_run(sc, binary, proxy, ca, work, f"{i}-{label}",
                                       stored.get(label))
        # what the authenticate scenario stored is used by the later ones
        if sc["name"] == "authenticate":
            for label in runs:
                keep = os.path.join(work, f"stored-{label}.toml")
                shutil.copy(runs[label]["stored"], keep)
                stored[label] = keep
        keys = ["exit", "stdout", "stderr", "requests", "credentials"]
        differences = [k for k in keys if runs["reference"][k] != runs["port"][k]]
        if differences:
            print(f"ERROR {sc['name']}: differs in {', '.join(differences)}")
            for k in differences:
                print(f"  reference {k}: {json.dumps(runs['reference'][k])[:1500]}")
                print(f"  port      {k}: {json.dumps(runs['port'][k])[:1500]}")
        else:
            same += 1
        results.append({"scenario": sc["name"], "args": sc["args"], "same": not differences,
                        "exit": runs["reference"]["exit"], "tty": sc["tty"] is not None,
                        "requests": len(runs["reference"]["requests"])})
    # Crossed: the credentials each compiler stored, read by the other.
    crossed = 0
    if "reference" in stored and not only:
        sc = s("crossed", RETIRE, {("POST", "/api/oauth/token"): TOKENS2,
                                   ("POST", RELEASE + "/retire"): (204, None)},
               tty=[(PROMPT_PASSWORD, "pässwörd-1\r"), (PROMPT_OTP, "654321\r")],
               before="stored")
        for reader, writer in (("reference", "port"), ("port", "reference")):
            binary = reference if reader == "reference" else port
            run = scenario_run(sc, binary, proxy, ca, work, f"crossed-{reader}", stored[writer])
            ok = run["exit"] == 0 and any(r["request"].endswith("/retire")
                                          for r in run["requests"])
            print(f"credentials stored by {writer}, used by {reader}: "
                  f"{'ok' if ok else 'ERROR'}")
            crossed += ok
            if not ok:
                print(json.dumps(run)[:2000])
    total = len(results)
    print(f"{same} of {total} scenarios identical; crossed credentials {crossed} of 2")
    if out_json:
        with open(out_json, "w") as f:
            json.dump({"scenarios": results, "same": same, "total": total,
                       "crossed": crossed}, f, indent=1)
    shutil.rmtree(work, ignore_errors=True)
    sys.exit(0 if same == total and (only or crossed == 2) else 1)


if __name__ == "__main__":
    main()
