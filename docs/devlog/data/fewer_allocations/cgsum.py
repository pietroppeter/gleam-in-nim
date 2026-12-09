# Summarise a callgrind file: total, allocator and cycle-collector costs (inclusive), and allocation calls.
import subprocess, re, sys, json
def summary(path):
    tree = subprocess.run(['callgrind_annotate', '--tree=caller', '--inclusive=yes', '--threshold=100', path],
                          capture_output=True, text=True).stdout.split('\n')
    total = None; out = {}
    for l in tree:
        if 'PROGRAM TOTALS' in l: total = int(l.split()[0].replace(',', ''))
    pats = {'alloc': 'system::rawAlloc(var<system::MemRegion>, int) [',
            'dealloc': 'system::rawDealloc(var<system::MemRegion>, pointer) [clone .constprop.0] [',
            'cycles': 'system::rememberCycle(bool, ptr<system::RefHeader>, ptr<system::TNimTypeV2>) ['}
    for k, pat in pats.items():
        for i, l in enumerate(tree):
            if '*  ' in l and pat in l:
                out[k] = int(l.split()[0].replace(',', ''))
                n = 0; j = i - 1
                while j >= 0 and tree[j].strip():
                    m = re.search(r'\(([\d,]+)x\)', tree[j])
                    if m and '<' in tree[j]: n += int(m.group(1).replace(',', ''))
                    j -= 1
                out[k + 'Calls'] = n
                break
    out['total'] = total
    return out
print(json.dumps({p: summary(p) for p in sys.argv[1:]}, indent=1))
