//! The Erlang oracle: what the reference Gleam makes of a module, typed and
//! then compiled to Erlang, the way upstream's `assert_erl!` tests do it
//! (`compiler-core/src/erlang/tests.rs`, `compile_test_project`).
//!
//! Usage: erlang-driver FILE
//!
//! Each line of FILE is one case: fields separated by a tab, each escaped as in
//! tools/lexdump.nim (bytes outside printable ASCII, and the backslash, as
//! `\xHH`). The fields are the case's name, the module's source, then three
//! fields per dependency: its package, its module name and its source.
//!
//! A case whose name ends with `:windows_file_escaping_bug` is compiled from a
//! Windows path, as that test of erlang/tests.rs does.
//!
//! For each case it prints `== NAME`, then either `failed` (the dependencies
//! or the module did not compile, or the generator panicked) or `ok` and these
//! sections, each starting with a line `-- NAME`:
//!
//!   -- module        the typed module, as the generator reads it: `{:#?}` of
//!                    its name, documentation, `type_info.is_internal`,
//!                    `type_info.src_path`, the sorted unused definition
//!                    positions and the definitions
//!   -- erlang        the Erlang source, as `assert_erl!` snapshots it but
//!                    without hiding the echo helpers
//!   -- abstr         the binary output (`ErlangBinaryBuilder`, what
//!                    `gleam build` writes as `.abstr`), in hex, 64 bytes a line
//!   -- records       the record headers (`erlang::records`), each a line
//!                    `-- record NAME` then the text
//!
//! The typed module is printed so that the port's generator can be tested
//! before the port's type checker exists: tools/erlcheck reads it back.

use camino::{Utf8Path, Utf8PathBuf};
use erlang_generation::{ErlangBinaryBuilder, ErlangSourceBuilder};
use gleam_core::analyse::{ModuleAnalyzerConstructor, TargetSupport};
use gleam_core::build::{self, Origin, Target};
use gleam_core::config::PackageConfig;
use gleam_core::parse::parse_module;
use gleam_core::type_::{PRELUDE_MODULE_NAME, build_prelude};
use gleam_core::uid::UniqueIdGenerator;
use gleam_core::warning::{TypeWarningEmitter, WarningEmitter};
use itertools::Itertools;
use src_span::LineNumbers;
use std::io::{BufRead, Write};
use std::time::SystemTime;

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
    is_internal: bool,
    src_path: &'a Utf8PathBuf,
    unused_definition_positions: Vec<u32>,
    definitions: &'a gleam_core::ast::TypedDefinitions,
}

type Output = (String, String, String, String);

fn compile(
    src: &str,
    dependencies: &[(String, String, String)],
    path: &str,
) -> Option<Output> {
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
            target: Target::Erlang,
            ids: &ids,
            origin: Origin::Src,
            importable_modules: &modules,
            warnings: &TypeWarningEmitter::null(),
            direct_dependencies: &std::collections::HashMap::new(),
            dev_dependencies: &std::collections::HashSet::new(),
            target_support: TargetSupport::NotEnforced,
            package_config: &dep_config,
        }
        .infer_module(ast, LineNumbers::new(dep_src), "".into())
        .into_result().ok()?;
        let _ = modules.insert(dep_name.into(), dep.type_info);
        let _ = direct_dependencies.insert(dep_package.into(), ());
    }
    let path = Utf8PathBuf::from(path);
    let parsed = parse_module(path.clone(), src, &WarningEmitter::null()).ok()?;
    let mut config = PackageConfig::default();
    config.name = "thepackage".into();
    let mut ast = parsed.module;
    ast.name = "my/mod".into();
    let ast = ModuleAnalyzerConstructor::<()> {
        target: Target::Erlang,
        ids: &ids,
        origin: Origin::Src,
        importable_modules: &modules,
        warnings: &TypeWarningEmitter::null(),
        direct_dependencies: &direct_dependencies,
        dev_dependencies: &std::collections::HashSet::new(),
        target_support: TargetSupport::NotEnforced,
        package_config: &config,
    }
    .infer_module(ast, LineNumbers::new(src), path.clone())
    .into_result().ok()?;

    let mut built_module = build::Module {
        name: "my/mod".into(),
        code: src.into(),
        mtime: SystemTime::UNIX_EPOCH,
        input_path: path,
        origin: Origin::Src,
        ast,
        extra: parsed.extra,
        dependencies: vec![],
    };
    built_module.attach_doc_and_module_comments();
    let module = &built_module.ast;

    let input = GeneratorInput {
        name: &module.name,
        documentation: &module.documentation,
        is_internal: module.type_info.is_internal,
        src_path: &module.type_info.src_path,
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
    let erlang = gleam_core::erlang::module(
        ErlangSourceBuilder::default(),
        module,
        &line_numbers,
        Utf8Path::new("/root"),
    );
    let binary = gleam_core::erlang::module(
        ErlangBinaryBuilder::new(Some(&line_numbers)),
        module,
        &line_numbers,
        Utf8Path::new("/root"),
    );
    let abstr = binary
        .chunks(64)
        .map(|chunk| chunk.iter().map(|b| format!("{b:02x}")).collect::<String>())
        .join("\n");
    let records = gleam_core::erlang::records(module)
        .into_iter()
        .map(|(name, text)| format!("-- record {name}\n{text}"))
        .join("\n");
    Some((printed, erlang, abstr, records))
}

fn main() {
    std::panic::set_hook(Box::new(|_| {}));
    let file = std::env::args().nth(1).expect("usage: erlang-driver FILE");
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
        // As `windows_file_escaping_bug` in erlang/tests.rs, the only test
        // that compiles a module from another path.
        let path = if name.ends_with(":windows_file_escaping_bug") {
            "C:\\root\\project\\test\\my\\mod.gleam"
        } else {
            "/root/project/test/my/mod.gleam"
        };
        match std::panic::catch_unwind(|| compile(src, &dependencies, path)) {
            Ok(Some((module, erlang, abstr, records))) => {
                writeln!(out, "ok\n-- module\n{module}\n-- erlang\n{erlang}").expect("write");
                writeln!(out, "-- abstr\n{abstr}\n-- records\n{records}").expect("write");
            }
            _ => writeln!(out, "failed").expect("write"),
        }
    }
}
