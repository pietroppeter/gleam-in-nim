//! The exhaustiveness oracle: every `case` and `let` the reference type checker
//! compiles, with what its case compiler was given and what it gave back.
//!
//! Usage: exhaustiveness-driver FILE
//!
//! Each line of FILE is a JSON object: `{"name": ..., "src": ..., "deps":
//! [[package, module, src], ...]}`, a module and the modules it imports,
//! analysed as upstream's `compile_module` test helper analyses them (module
//! `test_module` of package `thepackage`, target Erlang).
//!
//! For each line it prints one JSON object: `{"name": ..., "records": [...]}`,
//! one record per case compiled while analysing the module itself (see
//! oracle.rs in the patched checkout), or `"error"` if a module does not parse
//! or a dependency does not type check.

use camino::Utf8PathBuf;
use gleam_core::analyse::{ModuleAnalyzerConstructor, TargetSupport};
use gleam_core::build::{Origin, Target};
use gleam_core::config::PackageConfig;
use gleam_core::exhaustiveness::oracle;
use gleam_core::parse::parse_module;
use gleam_core::type_::{PRELUDE_MODULE_NAME, build_prelude};
use gleam_core::uid::UniqueIdGenerator;
use gleam_core::warning::{TypeWarningEmitter, WarningEmitter};
use serde_json::{Value, json};
use src_span::LineNumbers;
use std::collections::{HashMap, HashSet};
use std::io::Write;

fn analyse(src: &str, deps: &[(String, String, String)]) -> Result<Vec<Value>, String> {
    let ids = UniqueIdGenerator::new();
    let mut modules = imbl::HashMap::new();
    let _ = modules.insert(PRELUDE_MODULE_NAME.into(), build_prelude(&ids));
    let mut direct_dependencies = HashMap::new();
    let (emitter, _emitted) = WarningEmitter::vector();

    for (package, name, module_src) in deps {
        let parsed = parse_module(Utf8PathBuf::from("test/path"), module_src, &emitter)
            .map_err(|_| format!("syntax error in {name}"))?;
        let mut ast = parsed.module;
        ast.name = name.as_str().into();
        let mut config = PackageConfig::default();
        config.name = package.as_str().into();
        let module = ModuleAnalyzerConstructor::<()> {
            target: Target::Erlang,
            ids: &ids,
            origin: Origin::Src,
            importable_modules: &modules,
            warnings: &TypeWarningEmitter::null(),
            direct_dependencies: &HashMap::new(),
            dev_dependencies: &HashSet::new(),
            target_support: TargetSupport::NotEnforced,
            package_config: &config,
        }
        .infer_module(ast, LineNumbers::new(module_src), "".into())
        .into_result()
        .map_err(|_| format!("type error in {name}"))?;
        let _ = modules.insert(name.as_str().into(), module.type_info);
        if package != "non-dependency-package" {
            let _ = direct_dependencies.insert(package.as_str().into(), ());
        }
    }

    let parsed = parse_module(Utf8PathBuf::from("test/path"), src, &emitter)
        .map_err(|_| "syntax error".to_string())?;
    let mut ast = parsed.module;
    ast.name = "test_module".into();
    let mut config = PackageConfig::default();
    config.name = "thepackage".into();
    let warnings = TypeWarningEmitter::new("/src/warning/wrn.gleam".into(), src.into(), emitter);
    oracle::start();
    let _ = ModuleAnalyzerConstructor::<()> {
        target: Target::Erlang,
        ids: &ids,
        origin: Origin::Src,
        importable_modules: &modules,
        warnings: &warnings,
        direct_dependencies: &direct_dependencies,
        dev_dependencies: &HashSet::from_iter(["dev_dependency".into()]),
        target_support: TargetSupport::Enforced,
        package_config: &config,
    }
    .infer_module(ast, LineNumbers::new(src), "".into());
    Ok(oracle::stop())
}

fn main() {
    let file = std::env::args().nth(1).expect("usage: exhaustiveness-driver FILE");
    let text = std::fs::read_to_string(file).expect("read cases file");
    let stdout = std::io::stdout();
    let mut out = std::io::BufWriter::new(stdout.lock());
    for line in text.lines().filter(|line| !line.trim().is_empty()) {
        let case: Value = serde_json::from_str(line).expect("a JSON line");
        let src = case["src"].as_str().expect("src");
        let deps: Vec<(String, String, String)> = case["deps"]
            .as_array()
            .map(|deps| {
                deps.iter()
                    .map(|dep| {
                        let part = |i: usize| dep[i].as_str().expect("dep").to_string();
                        (part(0), part(1), part(2))
                    })
                    .collect()
            })
            .unwrap_or_default();
        let result = match analyse(src, &deps) {
            Ok(records) => json!({ "name": case["name"], "records": records }),
            Err(error) => json!({ "name": case["name"], "error": error }),
        };
        writeln!(out, "{result}").expect("write");
    }
}
