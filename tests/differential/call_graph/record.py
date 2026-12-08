"""Reads upstream's call graph tests (compiler-core/src/call_graph/
into_dependency_order_tests.rs) and writes tests/golden/call_graph/cases.json
for tests/test_call_graph.nim: per test its functions (name, argument names,
body source), its constants (name, value source) and the expected order, or
"error" for the tests that expect `unwrap_err`.

    python3 tests/differential/call_graph/record.py [reference/gleam]
"""
import json, os, re, sys

ref = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("GLEAM_REF", "reference/gleam")
src = open(os.path.join(ref, "compiler-core/src/call_graph/into_dependency_order_tests.rs")).read()
here = os.path.dirname(os.path.abspath(__file__))
out = os.path.join(here, "..", "..", "golden", "call_graph", "cases.json")

STRING = r'(?:r#"(?:.|\n)*?"#|"(?:\\.|[^"\\])*")'

def unquote(s):
    if s.startswith('r#"'):
        return s[3:-2]
    return json.loads(s)

def strings(text):
    return [unquote(m) for m in re.findall(STRING, text)]

cases = []
for m in re.finditer(r'#\[test\]\s*fn (\w+)\(\) \{(.*?)\n\}', src, re.S):
    name, body = m.group(1), m.group(2)
    functions = []
    fm = re.search(r'let functions = &?\[(.*?)\];[ \t]*\n', body, re.S)
    if fm:
        for t in re.finditer(r'\(\s*(' + STRING + r'),\s*\[(.*?)\]\.as_slice\(\),\s*(' + STRING + r'),?\s*\)', fm.group(1), re.S):
            functions.append([unquote(t.group(1)), strings(t.group(2)), unquote(t.group(3))])
    constants = []
    cm = re.search(r'let constants = &?\[(.*?)\];[ \t]*\n', body, re.S)
    if cm:
        for t in re.finditer(r'\(\s*(' + STRING + r'),\s*(' + STRING + r')\s*\)', cm.group(1), re.S):
            constants.append([unquote(t.group(1)), unquote(t.group(2))])
    if "unwrap_err" in body:
        expected = "error"
    else:
        em = re.search(r'\.unwrap\(\),\s*(vec!\[.*?\]|Vec::<Vec<EcoString>>::new\(\))\s*\);', body, re.S)
        if em.group(1).startswith("Vec::"):
            expected = []
        else:
            expected = [strings(level) for level in re.findall(r'vec!\[([^\[\]]*)\]', em.group(1))]
    cases.append({"test": name, "functions": functions, "constants": constants, "expected": expected})

os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, "w") as f:
    json.dump(cases, f, indent=1, ensure_ascii=False)
    f.write("\n")
print("recorded", len(cases), "cases in", os.path.normpath(out))
