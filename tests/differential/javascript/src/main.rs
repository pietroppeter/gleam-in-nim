//! The JavaScript oracle: what the reference Gleam makes of a module, typed
//! and then compiled to JavaScript, the way upstream's `assert_js!` tests do
//! it (`compiler-core/src/javascript/tests.rs`, `compile` and `compile_js`).
//!
//! Usage: javascript-driver FILE
//!
//! Each line of FILE is one case, in the format of the Erlang oracle
//! (tests/differential/erlang): fields separated by a tab, each escaped as in
//! tools/lexdump.nim; the case's name, the module's source, then three fields
//! per dependency: its package, its module name and its source.
//!
//! For each case it prints `== NAME`, then either `failed` (the dependencies
//! or the module did not compile, or the generator panicked) or `ok` and these
//! sections, each starting with a line `-- NAME`:
//!
//!   -- module        the typed module, as the generator reads it: `{:#?}` of
//!                    its name, documentation, `type_info.package`,
//!                    `type_info.src_path`, `type_info.is_internal`,
//!                    `type_info.accessors`, the sorted unused definition
//!                    positions and the definitions
//!   -- javascript    the JavaScript, as `assert_js!` snapshots it but without
//!                    hiding the echo template
//!   -- typescript    the TypeScript declarations (`ts_declaration`)
//!
//! The typed module is printed so that the port's generator can be tested
//! before the port's type checker exists: tools/jsgencheck.nim reads it back.

use camino::{Utf8Path, Utf8PathBuf};
use gleam_core::analyse::{ModuleAnalyzerConstructor, TargetSupport};
use gleam_core::build::{Origin, Target};
use gleam_core::config::PackageConfig;
use gleam_core::build::package_compiler::StdlibPackage;
use gleam_core::codegen::TypeScriptDeclarations;
use gleam_core::javascript::ModuleConfig;
use gleam_core::parse::parse_module;
use gleam_core::type_::{PRELUDE_MODULE_NAME, build_prelude};
use gleam_core::uid::UniqueIdGenerator;
use gleam_core::warning::{TypeWarningEmitter, WarningEmitter};
use itertools::Itertools;
use src_span::LineNumbers;
use std::collections::BTreeMap;
use std::io::{BufRead, Write};

fn unescape(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'\\' && i + 3 < b.len() && b[i + 1] == b'x' {
            let hex = std::str::from_utf8(&b[i + 2..i + 4]).expect("hex");
            out.push(u8::from_str_radix(hex, 16).expect("hex digits"));
            i += 4;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).expect("utf-8 source")
}

/// What the generator reads of a typed module.
#[derive(Debug)]
#[allow(dead_code)]
struct GeneratorInput<'a> {
    name: &'a str,
    documentation: &'a Vec<ecow::EcoString>,
    package: &'a str,
    src_path: &'a Utf8PathBuf,
    is_internal: bool,
    accessors: BTreeMap<&'a ecow::EcoString, &'a gleam_core::type_::AccessorsMap>,
    unused_definition_positions: Vec<u32>,
    definitions: &'a gleam_core::ast::TypedDefinitions,
}

type Output = (String, String, String);

fn compile(src: &str, dependencies: &[(String, String, String)]) -> Option<Output> {
    let mut modules = imbl::HashMap::new();
    let ids = UniqueIdGenerator::new();
    let _ = modules.insert(PRELUDE_MODULE_NAME.into(), build_prelude(&ids));
    let mut direct_dependencies = std::collections::HashMap::new();
    for (dep_package, dep_name, dep_src) in dependencies {
        let mut dep_config = PackageConfig::default();
        dep_config.name = dep_package.into();
        let parsed =
            parse_module(Utf8PathBuf::from("test/path"), dep_src, &WarningEmitter::null()).ok()?;
        let mut ast = parsed.module;
        ast.name = dep_name.into();
        let dep = ModuleAnalyzerConstructor::<()> {
            target: Target::JavaScript,
            ids: &ids,
            origin: Origin::Src,
            importable_modules: &modules,
            warnings: &TypeWarningEmitter::null(),
            direct_dependencies: &std::collections::HashMap::new(),
            dev_dependencies: &std::collections::HashSet::new(),
            target_support: TargetSupport::Enforced,
            package_config: &dep_config,
        }
        .infer_module(ast, LineNumbers::new(dep_src), "".into())
        .into_result()
        .ok()?;
        let _ = modules.insert(dep_name.into(), dep.type_info);
        let _ = direct_dependencies.insert(dep_package.into(), ());
    }
    let parsed = parse_module(Utf8PathBuf::from("test/path"), src, &WarningEmitter::null()).ok()?;
    let mut ast = parsed.module;
    ast.name = "my/mod".into();
    let mut config = PackageConfig::default();
    config.name = "thepackage".into();
    let module = ModuleAnalyzerConstructor::<()> {
        target: Target::JavaScript,
        ids: &ids,
        origin: Origin::Src,
        importable_modules: &modules,
        warnings: &TypeWarningEmitter::null(),
        direct_dependencies: &direct_dependencies,
        dev_dependencies: &std::collections::HashSet::new(),
        target_support: TargetSupport::NotEnforced,
        package_config: &config,
    }
    .infer_module(ast, LineNumbers::new(src), "src/module.gleam".into())
    .into_result()
    .ok()?;

    let input = GeneratorInput {
        name: &module.name,
        documentation: &module.documentation,
        package: &module.type_info.package,
        src_path: &module.type_info.src_path,
        is_internal: module.type_info.is_internal,
        accessors: module.type_info.accessors.iter().collect(),
        unused_definition_positions: module
            .unused_definition_positions
            .iter()
            .copied()
            .sorted()
            .collect(),
        definitions: &module.definitions,
    };
    let printed = format!("{input:#?}");
    let line_numbers = LineNumbers::new(src);
    let (javascript, _) = gleam_core::javascript::module(ModuleConfig {
        module: &module,
        line_numbers: &line_numbers,
        src: &"".into(),
        typescript: TypeScriptDeclarations::None,
        source_map: false,
        stdlib_package: StdlibPackage::Present,
        path: Utf8Path::new("src/module.gleam"),
        project_root: "project/root".into(),
    });
    let typescript = gleam_core::javascript::ts_declaration(&module);
    Some((printed, javascript, typescript))
}

fn main() {
    std::panic::set_hook(Box::new(|_| {}));
    let file = std::env::args().nth(1).expect("usage: javascript-driver FILE");
    let input = std::fs::File::open(&file).expect("open FILE");
    let mut out = std::io::BufWriter::new(std::io::stdout().lock());
    for line in std::io::BufReader::new(input).lines() {
        let line = line.expect("read");
        if line.is_empty() {
            continue;
        }
        let fields: Vec<String> = line.split('\t').map(unescape).collect();
        let name = &fields[0];
        let src = &fields[1];
        let dependencies: Vec<(String, String, String)> = fields[2..]
            .chunks(3)
            .map(|c| (c[0].clone(), c[1].clone(), c[2].clone()))
            .collect();
        writeln!(out, "== {name}").expect("write");
        match std::panic::catch_unwind(|| compile(src, &dependencies)) {
            Ok(Some((module, javascript, typescript))) => {
                writeln!(out, "ok\n-- module\n{module}\n-- javascript\n{javascript}").expect("write");
                writeln!(out, "-- typescript\n{typescript}").expect("write");
            }
            _ => writeln!(out, "failed").expect("write"),
        }
    }
}
