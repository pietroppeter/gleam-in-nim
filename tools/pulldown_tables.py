# Writes src/gleam_in_nim/pulldown_cmark/tables.nim from the crates in the
# cargo registry: python3 tools/pulldown_tables.py src/gleam_in_nim/pulldown_cmark/tables.nim
import re, glob, sys
reg = glob.glob('/root/.cargo/registry/src/*/')[0]
pc = reg + 'pulldown-cmark-0.13.4/src/'
uc = reg + 'unicase-2.9.0/src/unicode/map.rs'
out = []
out.append('''# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2015 Google Inc.
# SPDX-FileCopyrightText: 2014-2026 Sean McArthur
#
# Not a port of a Gleam file. The tables of the Rust crate pulldown-cmark
# 0.13.4 (src/puncttable.rs, src/entities.rs), and the case folding table of
# the crate unicase 2.9.0 (src/unicode/map.rs, the table of its test
# `lookup_consistency`), written as Nim data by a script. Both crates are
# MIT (decision 0014; LICENSES/MIT-pulldown-cmark.txt, LICENSES/MIT-unicase.txt).

## The data of the Markdown parser: which characters are punctuation, the
## named HTML entities, and Unicode case folding.
''')
src = open(pc + 'puncttable.rs').read()
def arr(name):
    m = re.search(r'const ' + name + r': \[u16; (\d+)\] = \[(.*?)\];', src, re.S)
    body = re.sub(r'//[^\n]*', '', m.group(2))
    vals = [v.strip() for v in body.split(',') if v.strip()]
    return vals
for name in ['PUNCT_MASKS_ASCII', 'PUNCT_TAB', 'PUNCT_MASKS']:
    vals = arr(name)
    nim = ''.join(w.capitalize() for w in name.lower().split('_'))
    nim = nim[0].lower() + nim[1:]
    lines = []
    for i in range(0, len(vals), 10):
        lines.append('  ' + ', '.join(v.replace('0x', '0x') + "'u16" for v in vals[i:i+10]) + ',')
    out.append(f'const {nim}*: array[{len(vals)}, uint16] = [\n' + '\n'.join(lines) + '\n]\n')
ent = open(pc + 'entities.rs').read()
pairs = re.findall(r'\(b"([A-Za-z0-9]+)", "((?:\\u\{[0-9A-F]+\})+)"\)', ent)
def u8(s):
    cps = [int(h, 16) for h in re.findall(r'\\u\{([0-9A-F]+)\}', s)]
    return ''.join(chr(c) for c in cps).encode('utf-8')
def nimstr(b):
    return '"' + ''.join('\\x%02x' % c for c in b) + '"'
out.append(f'const entities*: array[{len(pairs)}, (string, string)] = [')
for k, v in pairs:
    out.append(f'  ("{k}", {nimstr(u8(v))}),')
out.append(']\n')
m = open(uc).read()
naive = m[m.index('fn lookup_naive'):]
singles = re.findall(r'0x([0-9a-f]+) => 0x([0-9a-f]+),', naive)
multi = re.findall(r'0x([0-9a-f]+) => return Fold::(?:Two|Three)\(((?:\'\\u\{[0-9a-f]+\}\',? ?)+)\)', naive)
out.append(f'const foldSingle*: array[{len(singles)}, (int32, int32)] = [')
for a, b in singles:
    out.append(f'  (0x{a}\'i32, 0x{b}\'i32),')
out.append(']\n')
out.append(f'const foldMulti*: array[{len(multi)}, (int32, string)] = [')
for a, b in multi:
    cps = [int(h, 16) for h in re.findall(r'\\u\{([0-9a-f]+)\}', b)]
    out.append(f'  (0x{a}\'i32, {nimstr("".join(chr(c) for c in cps).encode("utf-8"))}),')
out.append(']')
print(len(pairs), len(singles), len(multi), file=sys.stderr)
open(sys.argv[1], 'w').write('\n'.join(out) + '\n')
