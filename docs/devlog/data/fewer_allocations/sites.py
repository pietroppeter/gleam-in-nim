import json, sys
# (what, patterns, must be a copy): a copy is a block whose first frames include eqcopy/eqdup.
rules = [
 ('the names of a module, copied for each missing-patterns printer', ['newMissingPatternsGenerator'], True),
 ('an integer of the cache format, read through a new seq', ['readLe'], False),
 ('a closure for each search of the comments', ['indexOfFirstCommentBetween', 'isWithinComment'], False),
 ('whole syntax trees: parsed, loaded, grouped, ordered', ['module_loader::readSource', 'newInput', 'package_loader::run', 'initGroupedDefinitions', 'intoDependencyOrder', 'analyse::inferModule analyse.nim:14'], True),
 ('module interfaces: decoded, then built from the environment', ['compile_package::loadLibraries', 'loadCachedModule', 'analyse::inferModule'], True),
 ('values of the scope: looked up, then replaced', ['getVariable', 'X5BX5Deq_'], True),
]
def count(path):
    d = json.load(open(path)); ft = d['ftbl']
    res = {r[0]: 0 for r in rules}; tot = 0
    for pp in d['pps']:
        tot += pp['tbk']
        fr = [ft[i] for i in pp['fs']]
        ci = next((i for i, f in enumerate(fr[:8]) if 'eqcopy' in f or 'eqdup' in f), None)
        for name, pats, copy in rules:
            if copy:
                if ci is None: continue
                # the frames from the copy up to the first frame of ours that is not a copy
                j = ci
                while j < len(fr) and ('eqcopy' in fr[j] or 'eqdup' in fr[j]): j += 1
                s = ' | '.join(fr[ci:j + 2])
            else:
                s = ' | '.join(fr[:10])
            if any(p in s for p in pats):
                res[name] += pp['tbk']; break
    return tot, res
out = {}
for k, p in [('before', sys.argv[1]), ('after', sys.argv[2])]:
    tot, res = count(p); out[k] = {'total': tot, 'sites': res}
print(json.dumps(out, indent=1))
