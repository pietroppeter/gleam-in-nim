"""Documents for the differential test of reading gleam.toml and manifest.toml, hex-encoded, one
per line: the files of that name in the pinned Gleam repository (its test projects, Apache-2.0),
then COUNT random mutations of them (seed SEED): a value swapped for one of another kind, a key
renamed, dropped or added, a line added, a byte added or removed.

    python3 cases.py MODE REF SEED COUNT          MODE is manifest or config
    python3 cases.py MODE REF SEED 0 FILE...      the given files only, as they are
"""
import os, random, re, sys

mode, ref, seed, count = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
random.seed(seed)
name = "manifest.toml" if mode == "manifest" else "gleam.toml"
if len(sys.argv) > 5:
    files = sys.argv[5:]
else:
    files = sorted(os.path.join(d, name) for d, _, fs in os.walk(ref) if name in fs)
docs = []
for f in files:
    try:
        docs.append(open(f, "rb").read().decode())
    except UnicodeDecodeError:
        pass

VALUES = ['1', '-1', '0x10', '99999999999999999999', '999999999999999999999999999999999999999999', '1.5', 'inf', '-nan', '1e400', 'true',
  '1979-05-27', '07:32:00', '"x"', '""', '"1.0.0"', '"1.0"', '"~> 1.0"', '">= 1.0.0 and < 2.0.0"', '"bad"', '"ABCD"', '"abc"', '"A"', '"zz"',
  '[]', '["a"]', '[1]', '["gleam"]', '{}', '{ version = "1.0.0" }', '{ path = "../x" }', '{ path = "x" }', '{ git = "g", ref = "r" }',
  '{ git = "g", ref = "r", path = "" }', '{ git = "g", ref = "r", path = "/a" }', '{ version = "1.0.0", path = "x" }', '{ x = 1 }',
  '"hex"', '"git"', '"local"', '"Hello"', '"one-two"', '[[]]', '{ a = 1, b = 2 }', '"../a"', '"a/../b"', '"/abs"']
KEYS = ['name', 'version', 'build_tools', 'otp_app', 'requirements', 'source', 'outer_checksum', 'repo', 'commit', 'path', 'packages',
  'git', 'ref', 'x', 'Hello', 'type', 'description', 'licences', 'licenses', 'gleam', 'dependencies', 'dev_dependencies', 'dev-dependencies',
  'repository', 'links', 'erlang', 'javascript', 'target', 'internal_modules', 'documentation', 'docs', 'user', 'tag_prefix', 'tag-prefix',
  'host', 'url', 'title', 'href', 'deno', 'runtime', 'allow_net', 'location', 'extra_applications', 'application_start_module', 'pages', 'source']
PAIR = re.compile(r'([A-Za-z0-9_-]+) = ("(?:[^"\\\n]|\\.)*"|\[[^\[\]\n]*\]|\{[^{}\n]*\}|[^,\n}]+)')
def mutate(d):
    ops = random.randint(1, 3)
    for _ in range(ops):
        ms = list(PAIR.finditer(d))
        r = random.random()
        if not ms or r < 0.08:
            i = random.randrange(len(d) + 1)
            if random.random() < 0.5 and len(d) > 0: d = d[:i] + d[i+1:]
            else: d = d[:i] + random.choice(' ={}[],"\n.#x1') + d[i:]
            continue
        m = random.choice(ms)
        if r < 0.45: d = d[:m.start(2)] + random.choice(VALUES) + d[m.end(2):]
        elif r < 0.6: d = d[:m.start(1)] + random.choice(KEYS) + d[m.end(1):]
        elif r < 0.75:
            s, e = m.start(), m.end()
            if d[e:e+2] == ', ': e += 2
            d = d[:s] + d[e:]
        elif r < 0.9: d = d[:m.start()] + random.choice(KEYS) + ' = ' + random.choice(VALUES) + ', ' + d[m.start():]
        else:
            line = random.choice([random.choice(KEYS) + ' = ' + random.choice(VALUES), '[' + random.choice(KEYS) + ']', '[[' + random.choice(KEYS) + ']]'])
            lines = d.split('\n'); lines.insert(random.randrange(len(lines)+1), line); d = '\n'.join(lines)
    return d
for d in docs:
    print(d.encode().hex())
for _ in range(count):
    print(mutate(random.choice(docs)).encode().hex())
