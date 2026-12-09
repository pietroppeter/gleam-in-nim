# Times compile-package of gleam_stdlib and alii__arc with three allocators (the post Fewer allocations).
# Paths are those of the session that ran it: a -d:release build (Nim allocator), a -d:useMalloc build,
# and bump.c compiled with: gcc -O2 -shared -fPIC -o bump.so bump.c. Run from the repository root.
import subprocess, time, resource, os, sys, json, statistics, shutil
pkgs = {'stdlib': 'gleam-lang__stdlib', 'arc': 'alii__arc'}
variants = {
  'nim': ('/tmp/claude-0/ty/gleamc-new', {}),
  'malloc': ('/tmp/claude-0/ty/gleamc-um', {}),
  'region': ('/tmp/claude-0/ty/gleamc-um', {'LD_PRELOAD': '/tmp/claude-0/ty/arena/bump.so'}),
}
reps = int(sys.argv[1]) if len(sys.argv) > 1 else 5
res = {}
for pk, d in pkgs.items():
  p = os.path.abspath('.corpus-cache/' + d)
  for r in range(reps):
    for v, (b, env) in variants.items():
      out = '/tmp/claude-0/ty/arena/out-' + v
      shutil.rmtree(out, ignore_errors=True)
      e = dict(os.environ); e.update(env)
      cmd = [b, 'compile-package', '--target', 'erlang', '--package', p,
             '--out', out, '--lib', p + '/build/dev/erlang', '--no-beam']
      t = time.perf_counter()
      pr = subprocess.Popen(cmd, env=e, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
      _, status, ru = os.wait4(pr.pid, 0)
      dt = time.perf_counter() - t
      assert status == 0, (v, status)
      rss = ru.ru_maxrss
      res.setdefault(pk, {}).setdefault(v, {'s': [], 'rssKb': []})
      res[pk][v]['s'].append(round(dt, 4)); res[pk][v]['rssKb'].append(rss)
for pk in res:
  for v in res[pk]:
    s = res[pk][v]
    print(pk, v, 'median', statistics.median(s['s']), 's', 'rss', max(s['rssKb'])//1024, 'MB')
json.dump(res, open(sys.argv[2] if len(sys.argv) > 2 else '/tmp/claude-0/ty/arena/times.json', 'w'), indent=1)
