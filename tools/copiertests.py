# Translates compiler-core/src/build/native_file_copier/tests.rs into the body of
# tests/test_native_file_copier.nim: python3 tools/copiertests.py <tests.rs>.
# The tests are regular enough for a few patterns; an unknown statement is reported.
import re,sys
src=open(sys.argv[1]).read()
tests=re.findall(r'#\[test\]\s*fn (\w+)\(\) \{(.*?)\n\}\n', src, re.S)
out=[]
def stmts(body):
    res=[];cur='';depth=0;instr=False
    i=0
    while i<len(body):
        c=body[i]
        if c=='"' and (i==0 or body[i-1]!='\\'): instr=not instr
        if not instr:
            if c in '([{': depth+=1
            elif c in ')]}': depth-=1
            elif c==';' and depth==0:
                res.append(' '.join(cur.split())); cur=''; i+=1; continue
        cur+=c; i+=1
    if cur.strip(): res.append(' '.join(cur.split()))
    return res
def pathset(s):
    items=re.findall(r'"([^"]*)"', s)
    return 'toHashSet[string](['+', '.join('"%s"'%x for x in items)+'])' if items else 'initHashSet[string]()'
bad=[]
for name,body in tests:
    lines=['  test "%s":'%name]
    ok=True
    for s in stmts(body):
        s=re.sub(r'//[^\n]*','',s).strip()
        if not s: continue
        m=None
        if s=='let fs = InMemoryFileSystem::new()': lines.append('    let fs = newInMemoryFileSystem()'); continue
        m=re.fullmatch(r'let (\w+) = Utf8Path::new\("([^"]*)"\)',s)
        if m: lines.append('    let %s = "%s"'%m.groups()); continue
        m=re.fullmatch(r'fs\.write\(&?Utf8Path::new\("([^"]*)"\), "([^"]*)"\) ?\.unwrap\(\)',s)
        if m: lines.append('    fs.write("%s", "%s")'%m.groups()); continue
        m=re.fullmatch(r'fs\.write\(&(\w+), "([^"]*)"\) ?\.unwrap\(\)',s)
        if m: lines.append('    fs.write(%s, "%s")'%m.groups()); continue
        m=re.fullmatch(r'fs\.set_modification_time\(&(\w+), UNIX_EPOCH(?: \+ Duration::from_secs\((\d+)\))?\)',s)
        if m: lines.append('    fs.setModificationTime(%s, fromUnix(%s))'%(m.group(1),m.group(2) or 0)); continue
        m=re.fullmatch(r'let (mut )?copier = NativeFileCopier::new\( fs\.clone\(\), root\(\), root_out\(\), CheckModuleConflicts::(\w+), (.*?),? \)',s)
        if m: lines.append('    var copier = newNativeFileCopier(fs, "/", "/out", %s, %s)'%('true' if m.group(2)=='Check' else 'false', pathset(m.group(3)))); continue
        if s=='let copied = copier.run().unwrap()': lines.append('    let copied = copier.run()'); continue
        if s=='assert!(copier.run().is_ok())': lines.append('    discard copier.run()'); continue
        if s=='assert!(copier.run().is_err())': lines.append('    expect CompileFailure:\n      discard copier.run()'); continue
        if s=='assert!(!copied.any_elixir)': lines.append('    check not copied.anyElixir'); continue
        if s=='assert!(copied.any_elixir)': lines.append('    check copied.anyElixir'); continue
        if s=='assert!(copied.to_compile.is_empty())': lines.append('    check copied.toCompile.len == 0'); continue
        m=re.fullmatch(r'assert_eq!\( ?copied\.to_compile, vec!\[(.*?)\],? ?\)',s)
        if m: lines.append('    check copied.toCompile == @[%s]'%', '.join('"%s"'%x for x in re.findall(r'"([^"]*)"',m.group(1)))); continue
        m=re.fullmatch(r'assert_eq!\( HashMap::from\(\[(.*)\]\), fs\.into_contents\(\),? \)',s)
        if m:
            pairs=re.findall(r'\( ?Utf8PathBuf::from\("([^"]*)"\), "([^"]*)"\.into\(\) ?\)',m.group(1))
            lines.append('    check fs.intoContents == expected(@[%s])'%', '.join('("%s", "%s")'%p for p in pairs)); continue
        ok=False; bad.append((name,s)); break
    if ok: out.append('\n'.join(lines))
print('\n\n'.join(out))
for b in bad: print('UNTRANSLATED', b, file=sys.stderr)
print(len(tests), len(out), file=sys.stderr)
