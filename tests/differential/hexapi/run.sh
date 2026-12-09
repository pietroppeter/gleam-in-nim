#!/usr/bin/env bash
# The differential test of the API side of the Hex client: every request of
# publishing, docs, retiring, reverting, owners, keys and OAuth built by the
# hexpm crate of the pinned checkout (src/main.rs) and by
# src/gleam_in_nim/hexpm.nim (driver.nim) from the same arguments (names,
# versions and messages good and bad, quotes, control characters, UTF-8), and
# answers of every status and many bodies read by both; compared case by case.
# Nothing here talks to Hex.
#
#   tests/differential/hexapi/run.sh [OUT.json]
set -euo pipefail
out="${1:+$(realpath -m "$1")}"
cd "$(dirname "${BASH_SOURCE[0]}")"
root="$(cd ../../.. && pwd)"
work="$(mktemp -d)"
trap '[[ -n "${KEEP:-}" ]] || rm -rf "$work"' EXIT; [[ -n "${KEEP:-}" ]] && echo "work: $work"
cargo build --quiet --release --offline 2> "$work/cargo.log" || { cat "$work/cargo.log"; exit 1; }
nim c --hints:off --warnings:off -d:release --path:"$root/src" -o:"$work/driver" driver.nim
python3 -I - > "$work/cases" <<'PY'
import itertools, json, random
rng = random.Random(4)
h = lambda s: (s.encode() if isinstance(s, str) else s).hex()
o = lambda s: "-" if s is None else h(s)
names = ["gleam_stdlib", "a", "a1_b", "not valid", "Upper", "1abc", "", "é_pkg", "aé", "a日本",
         "a-b", "a/../b", "a\"b", "_x", "á", "a​"]
versions = ["1.0.0", "1.0.0-rc.1+build.5", "0.8.0", "1.0 0", "", "v1", "é", "1.0.0/x", "1_0", "-"]
messages = [None, "", "Use v2 instead", "quote \" and \\ backslash", "ctrl \x01\x1f\n\t\r\b\x0c\x7f",
            "unicode é 日本 🎉", "</script>"]
creds = ["k:" + h("my-api-key"), "o:" + h("token") + ":" + h("123456"), "k:" + h(""),
         "o:" + h("tok \"en") + ":" + h("")]
tarballs = [b"", b"\x1f\x8b\x08\x00tar", bytes(rng.randrange(256) for _ in range(64))]
cases = []
for n, v in itertools.product(names, versions):
    c = rng.choice(creds)
    cases.append(["remove_docs", h(n), h(v), c])
    cases.append(["revert", h(n), h(v), c])
    cases.append(["publish_docs", h(n), h(v), h(rng.choice(tarballs)), c])
    cases.append(["retire", h(n), h(v), rng.choice(["other", "invalid", "security", "deprecated", "renamed"]),
                  o(rng.choice(messages)), c])
    cases.append(["unretire", h(n), h(v), c])
for n in names:
    for c in creds:
        cases.append(["remove_api_key", h(n), c])
        cases.append(["add_owner", h(n), h("someone@example.com"), rng.choice(["full", "maintainer"]), c])
        cases.append(["transfer_owner", h(n), h("user name"), c])
        cases.append(["remove_owner", h(n), h(n), c])
        cases.append(["revoke", h(n), c])
        cases.append(["me", c])
for t in tarballs:
    for c in creds:
        for r in ("true", "false"):
            cases.append(["publish_package", h(t), c, r])
for m in messages:
    if m is None: continue
    cases.append(["device_auth", h(m), h("Gleam (" + m + ")")])
    cases.append(["refresh", h(m), h(m)])
statuses = ["100", "200", "201", "204", "299", "302", "400", "401", "402", "403", "404", "409", "418",
            "422", "425", "429", "451", "500", "503", "599"]
auths = [None, 'Bearer realm="hex", error="invalid_totp"', 'Bearer realm="hex"', "Basic"]
bodies = [b"", b'{"message":"invalid API key","status":401}',
          b'{"errors":{"inserted_at":"can only modify a release up to one hour after publication"}}',
          b'{"errors":{"inserted_at":"must include the --replace flag to update an existing release"}}',
          b'{"errors":{"inserted_at":"can only delete a release up to one hour after publication"}}',
          b'{"errors":{"tar":"file too big: metadata.config"}}', b"\xff\xfe broken utf-8 \xc3",
          "unicode é 日本".encode()]
for fn in ["remove_api_key", "retire", "unretire", "remove_docs", "publish_docs", "publish_package",
           "revert", "add_owner", "transfer_owner", "remove_owner", "revoke"]:
    for s in statuses:
        cases.append(["resp", fn, s, o(rng.choice(auths)), h(rng.choice(bodies))])
        if s in ("401", "422"):
            for a in auths:
                for b in bodies:
                    cases.append(["resp", fn, s, o(a), h(b)])
tokens = [b'{"access_token":"at","refresh_token":"rt"}', b'{"access_token":"a\\"t","refresh_token":"r\\u00e9"}',
          b'{"access_token":"at"}', b'{"access_token":1,"refresh_token":"rt"}', b"not json", b"",
          b'{"refresh_token":"rt","access_token":"at","extra":true}', b"[]"]
for s in statuses:
    for b in tokens:
        cases.append(["resp", "refresh", s, "-", h(b)])
mes = [b'{"username":"lpil"}', b'{"username":"\\u00e9 x","email":"e"}', b'{"user":"x"}', b'{"username":null}', b"x"]
for s in statuses:
    for b in mes:
        cases.append(["resp", "me", s, "-", h(b)])
auths_ok = [
    {"device_code": "dc", "user_code": "UC-1", "verification_uri": "https://hex.pm/oauth/device"},
    {"device_code": "dc", "user_code": "UC-1", "verification_uri": "https://hex.pm/oauth/device",
     "verification_uri_complete": "https://hex.pm/oauth/device?user_code=UC-1", "interval": 7},
    {"device_code": "dc", "user_code": "UC-1", "verification_uri": "u", "verification_uri_complete": None, "interval": 0},
    {"device_code": "dc", "user_code": "UC-1", "verification_uri": "u", "interval": 40},
    {"device_code": "dc", "user_code": "UC-1"},
    {"device_code": "dc", "user_code": "UC-1", "verification_uri": "u", "interval": "5"},
    {"device_code": "dc", "user_code": "UC-1", "verification_uri": "u", "interval": -1},
    {"device_code": "d\"c", "user_code": "U\nC", "verification_uri": "é"},
]
polls = [
    [], ["400:" + h('{"error":"authorization_pending"}')],
    ["400:" + h('{"error":"slow_down"}')] * 4 + ["200:" + h('{"access_token":"a","refresh_token":"r"}')],
    ["403:" + h('{"error":"access_denied"}')], ["400:" + h('{"error":"expired_token"}')],
    ["400:" + h('{"error":"something_else"}')], ["500:" + h("oops")], ["200:" + h("{}")],
    ["200:" + h('{"access_token":"a"}')], ["400:" + h('{"error":"slow_down","access_token":"a","refresh_token":"r"}')],
]
for s in ["200", "201", "429", "500"]:
    for a in auths_ok:
        for p in polls:
            cases.append(["resp", "device", s, "-", h(json.dumps(a))] + p)
cases.append(["resp", "device", "200", "-", h("garbage")])
for c in cases: print("\t".join(c))
PY
target/release/hexapi-driver < "$work/cases" > "$work/rs.out"
"$work/driver" < "$work/cases" > "$work/nim.out"
python3 -I - "$work/cases" "$work/rs.out" "$work/nim.out" "${out:-}" <<'PY'
import json, sys
cases = [l for l in open(sys.argv[1]).read().split("\n") if l]
def blocks(path):
    return open(path, encoding="utf-8", errors="replace").read().split(".\n")[:-1]
rs, nim = blocks(sys.argv[2]), blocks(sys.argv[3])
assert len(rs) == len(cases) == len(nim), (len(rs), len(cases), len(nim))
different = 0
for case, a, b in zip(cases, rs, nim):
    if a != b:
        different += 1
        if different <= 10:
            print("ERROR case", case[:3], "\n  rust:", a.replace("\n", " | ")[:300], "\n  nim: ", b.replace("\n", " | ")[:300])
same = len(cases) - different
print(f"hexapi: {same} of {len(cases)} cases identical, {different} different")
if sys.argv[4]:
    json.dump({"cases": len(cases), "identical": same}, open(sys.argv[4], "w"))
sys.exit(1 if different else 0)
PY
