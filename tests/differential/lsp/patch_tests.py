"""Adds a recorder to upstream's language server test project (a copy of it).

Every time a test builds its project and puts the cursor somewhere, the
recorder appends one JSON line to the file named by $LSP_CASES: the test's
name, which module the cursor is in, the position, and every module of the
project. Nothing else changes, so the tests still pass and the snapshots stay
the reference. Idempotent: run it twice, the file is patched once.
"""
import re, sys

path = sys.argv[1]
src = open(path).read()
if "fn record_case" in src:
    sys.exit(0)

recorder = r'''
    fn record_case(&self, origin: &str, module: &str, position: Position) {
        let Ok(file) = std::env::var("LSP_CASES") else { return };
        let pairs = |modules: &Vec<(&str, &str)>| {
            modules.iter().map(|(n, s)| serde_json::json!([n, s])).collect::<Vec<_>>()
        };
        let mut packages: Vec<_> = self.package_modules.iter().collect();
        packages.sort_by_key(|(name, _)| **name);
        let packages: Vec<_> = packages
            .into_iter()
            .map(|(name, modules)| serde_json::json!([name, pairs(modules)]))
            .collect();
        let line = serde_json::json!({
            "test": std::thread::current().name().unwrap_or("").to_string(),
            "origin": origin,
            "module": module,
            "line": position.line,
            "character": position.character,
            "src": self.src,
            "modules": pairs(&self.root_package_modules),
            "dep": pairs(&self.dependency_modules),
            "test_modules": pairs(&self.test_modules),
            "dev": pairs(&self.dev_modules),
            "hex": pairs(&self.hex_modules),
            "dev_hex": pairs(&self.dev_hex_modules),
            "indirect_hex": pairs(&self.indirect_hex_modules),
            "packages": packages,
        });
        use std::io::Write;
        let mut out = std::fs::OpenOptions::new().create(true).append(true).open(file).unwrap();
        writeln!(out, "{line}").unwrap();
    }
'''
extra = r'''
/// Records a detail of the request a test makes (the name to rename to, the
/// completion to apply, the prefix typed before the code): one JSON line with
/// the test's name, joined to its case by tools/lspcheck.nim.
pub fn record_extra(key: &str, value: &str) {
    let Ok(file) = std::env::var("LSP_CASES") else { return };
    let line = serde_json::json!({
        "test": std::thread::current().name().unwrap_or("").to_string(),
        "extra": { key: value },
    });
    use std::io::Write;
    let mut out = std::fs::OpenOptions::new().create(true).append(true).open(file).unwrap();
    writeln!(out, "{line}").unwrap();
}
'''
src = src.replace("pub const LSP_TEST_ROOT_PACKAGE_NAME", extra + "\npub const LSP_TEST_ROOT_PACKAGE_NAME", 1)

anchor = "impl<'a> TestProject<'a> {\n"
assert anchor in src
src = src.replace(anchor, anchor + recorder, 1)

calls = {
    "pub fn positioned_with_io(\n": 'self.record_case("src", LSP_TEST_ROOT_PACKAGE_NAME, position);',
    "pub fn positioned_with_io_in_src(\n": 'self.record_case("src", module, position);',
    "pub fn positioned_with_io_in_test(\n": 'self.record_case("test", test_name, position);',
    "pub fn positioned_with_io_in_dev(\n": 'self.record_case("dev", test_name, position);',
}
for head, call in calls.items():
    i = src.index("    " + head)
    j = src.index("{\n", src.index(") -> (", i)) + 2
    src = src[:j] + "        " + call + "\n" + src[j:]
open(path, "w").write(src)

# The test helpers whose arguments the snapshot does not show.
import os
tests_dir = os.path.join(os.path.dirname(path), "tests")
helpers = {
    "completion.rs": [
        ("fn completion_with_prefix(tester: TestProject<'_>, prefix: &str) -> Vec<CompletionItem> {\n",
         'super::record_extra("prefix", prefix);'),
        ("fn apply_completion(src: &str, completions: Vec<CompletionItem>, value: &str) -> String {\n",
         'super::record_extra("apply", value);'),
    ],
    "rename.rs": [
        ("fn rename(\n    tester: &TestProject<'_>,\n    new_name: &str,\n    position: Position,\n) -> Result<Option<(Range, WorkspaceEdit)>, String> {\n",
         'super::record_extra("new_name", new_name);'),
        ("fn rename_files(tester: &TestProject<'_>, renames: &[(&str, &str)]) -> HashMap<String, String> {\n",
         'super::record_extra("renames", &serde_json::to_string(renames).unwrap());'),
    ],    "action.rs": [
        ("        let range = range_selector.find_range(&code);\n",
         'super::record_extra("range", &format!("[{},{},{},{}]", range.start.line, range.start.character, range.end.line, range.end.character));'),
        ("fn actions_with_title(\n    titles: Vec<&str>,\n    tester: &TestProject<'_>,\n    origin: Origin,\n    module: &str,\n    range_selector: RangeSelector,\n) -> Vec<lsp_types::CodeAction> {\n",
         'super::record_extra("titles", &serde_json::to_string(&titles).unwrap());'),
    ],
}
for name, edits in helpers.items():
    helper = os.path.join(tests_dir, name)
    text = open(helper).read()
    for head, call in edits:
        assert head in text, (name, head)
        text = text.replace(head, head + "    " + call + "\n", 1)
    open(helper, "w").write(text)
