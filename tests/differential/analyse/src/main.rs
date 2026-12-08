//! The analysis oracle: what the reference Gleam type checker makes of a module.
//!
//! Usage: analyse-driver [--target:erlang|javascript] [--only:SECTION,...] FILE
//!        analyse-driver --statements FILE
//!
//! Each line of FILE is one module source, escaped as in tools/lexdump.nim
//! (bytes outside printable ASCII, and the backslash, as `\xHH`). The module is
//! analysed alone, with only the prelude to import, the way upstream's
//! `compile_module` test helper does it: module `test_module` of package
//! `thepackage`, origin `src`.
//!
//! For each source it prints `== N`, then one of
//!
//!   syntax-error   the parser refused it; nothing else follows
//!   ok             no type error
//!   partial        type errors, and a typed module all the same
//!   error          type errors, and no module
//!
//! and then sections, each starting with a line `-- NAME`:
//!
//!   -- values        one line per value of the module's interface, sorted by
//!                    name: publicity, name, and its type as Gleam prints it
//!   -- types         one line per type of the interface, sorted: publicity,
//!                    name, its type with its parameters
//!   -- definitions   the typed tree, `{:#?}` of the module's definitions
//!   -- errors        `{:#?}` of each type error, in order
//!   -- warnings      `{:#?}` of each warning of the type checker, in order
//!   -- locate        only with `--only:locate`: what `find_node` answers at
//!                    each byte (src/locate.rs)
//!
//! With `--statements` each source is a sequence of statements, typed the way
//! upstream's `assert_infer!` and `assert_error!` tests type them. After `ok`
//! come `-- type` (the type of the last statement, as Gleam prints it) and
//! `-- statements` (`{:#?}` of the typed statements); after `error`, the
//! section `-- errors`.
//!
//! A source on which the reference compiler itself panics prints `panic` and
//! the first line of the panic's message, and the run goes on.
//!
//! `--only:values,errors` prints just those sections: a port of the type
//! checker can be compared with the oracle on the types it infers long
//! before it can print a whole typed tree.

mod locate;

use camino::Utf8PathBuf;
use gleam_core::analyse::{ModuleAnalyzerConstructor, TargetSupport};
use gleam_core::build::{Origin, Outcome, Target};
use gleam_core::config::PackageConfig;
use src_span::LineNumbers;
use gleam_core::parse::parse_module;
use gleam_core::type_::pretty::Printer;
use gleam_core::type_::{build_prelude, PRELUDE_MODULE_NAME};
use gleam_core::uid::UniqueIdGenerator;
use gleam_core::warning::{TypeWarningEmitter, Warning, WarningEmitter};
use itertools::Itertools;
use std::collections::{HashMap, HashSet};
use std::io::Write;

fn unescape(s: &str) -> Vec<u8> {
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
    out
}

/// The first line of a panic's message.
fn panic_message(payload: &Box<dyn std::any::Any + Send>) -> String {
    let message = if let Some(s) = payload.downcast_ref::<&str>() {
        s.to_string()
    } else if let Some(s) = payload.downcast_ref::<String>() {
        s.clone()
    } else {
        "(no message)".to_string()
    };
    message.lines().next().unwrap_or("").to_string()
}

fn main() {
    // The panics of the reference are printed as a case's outcome, not on stderr.
    std::panic::set_hook(Box::new(|_| {}));
    let mut target = Target::Erlang;
    let mut only: Option<HashSet<String>> = None;
    let mut file = None;
    let mut statements = false;
    for arg in std::env::args().skip(1) {
        if arg == "--statements" {
            statements = true;
        } else if let Some(name) = arg.strip_prefix("--target:") {
            target = match name {
                "erlang" => Target::Erlang,
                "javascript" => Target::JavaScript,
                other => panic!("unknown target {other}"),
            };
        } else if let Some(names) = arg.strip_prefix("--only:") {
            only = Some(names.split(',').map(String::from).collect());
        } else {
            file = Some(arg);
        }
    }
    let wants = |section: &str| only.as_ref().is_none_or(|names| names.contains(section));
    let text = std::fs::read_to_string(file.expect("usage: analyse-driver FILE"))
        .expect("read sources file");
    let stdout = std::io::stdout();
    let mut out = std::io::BufWriter::new(stdout.lock());

    for (index, line) in text.lines().enumerate() {
        writeln!(out, "== {}", index + 1).expect("write");
        let Ok(src) = String::from_utf8(unescape(line)) else {
            writeln!(out, "not utf8").expect("write");
            continue;
        };
        if statements {
            if gleam_core::parse::parse_statement_sequence(&src).is_err() {
                writeln!(out, "syntax-error").expect("write");
                continue;
            }
            let outcome = std::panic::catch_unwind(|| {
                gleam_core::type_::oracle::compile_statement_sequence(&src)
            });
            let outcome = match outcome {
                Ok(outcome) => outcome,
                Err(payload) => {
                    writeln!(out, "panic\n{}", panic_message(&payload)).expect("write");
                    continue;
                }
            };
            match outcome {
                Ok(typed) => {
                    writeln!(out, "ok").expect("write");
                    if wants("type") {
                        let type_ = Printer::new().pretty_print(typed.last().type_().as_ref(), 0);
                        writeln!(out, "-- type\n{}", type_.replace('\n', "\\n")).expect("write");
                    }
                    if wants("statements") {
                        writeln!(out, "-- statements\n{typed:#?}").expect("write");
                    }
                }
                Err((errors, _names)) => {
                    writeln!(out, "error").expect("write");
                    if wants("errors") {
                        writeln!(out, "-- errors").expect("write");
                        for error in &errors {
                            writeln!(out, "{error:#?}").expect("write");
                        }
                    }
                }
            }
            continue;
        }
        let (emitter, emitted) = WarningEmitter::vector();
        let Ok(parsed) = parse_module(Utf8PathBuf::from("test/path"), &src, &emitter) else {
            writeln!(out, "syntax-error").expect("write");
            continue;
        };
        // The warnings of the parser are the parser oracle's business.
        let _ = emitted.take();

        // Fresh ids for every module, so the numbers of type variables do not
        // depend on what came before in the file.
        let ids = UniqueIdGenerator::new();
        let mut modules = imbl::HashMap::new();
        let _ = modules.insert(PRELUDE_MODULE_NAME.into(), build_prelude(&ids));
        let mut ast = parsed.module;
        ast.name = "test_module".into();
        let mut config = PackageConfig::default();
        config.name = "thepackage".into();
        let warnings =
            TypeWarningEmitter::new("/src/warning/wrn.gleam".into(), src.clone().into(), emitter);
        let outcome = ModuleAnalyzerConstructor::<()> {
            target,
            ids: &ids,
            origin: Origin::Src,
            importable_modules: &modules,
            warnings: &warnings,
            direct_dependencies: &HashMap::new(),
            dev_dependencies: &HashSet::new(),
            target_support: TargetSupport::Enforced,
            package_config: &config,
        }
        .infer_module(ast, LineNumbers::new(&src), "".into());

        let (status, module, errors) = match outcome {
            Outcome::Ok(module) => ("ok", Some(module), vec![]),
            Outcome::PartialFailure(module, errors) => ("partial", Some(module), errors.into_vec()),
            Outcome::TotalFailure(errors) => ("error", None, errors.into_vec()),
        };
        writeln!(out, "{status}").expect("write");

        if let Some(module) = &module {
            if wants("values") {
                writeln!(out, "-- values").expect("write");
                for (name, value) in module.type_info.values.iter().sorted_by_key(|(k, _)| *k) {
                    let type_ = Printer::new().pretty_print(&value.type_, 0);
                    writeln!(out, "{:?} {name}: {}", value.publicity, type_.replace('\n', "\\n"))
                        .expect("write");
                }
            }
            if wants("types") {
                writeln!(out, "-- types").expect("write");
                for (name, type_) in module.type_info.types.iter().sorted_by_key(|(k, _)| *k) {
                    let printed = Printer::new().pretty_print(&type_.type_, 0);
                    writeln!(out, "{:?} {name}: {}", type_.publicity, printed.replace('\n', "\\n"))
                        .expect("write");
                }
            }
            if wants("definitions") {
                writeln!(out, "-- definitions\n{:#?}", module.definitions).expect("write");
            }
            // Only when asked for by name: `--only:locate`.
            if only.as_ref().is_some_and(|names| names.contains("locate")) {
                writeln!(out, "-- locate").expect("write");
                let mut modules = modules.clone();
                let _ = modules.insert(module.name.clone(), module.type_info.clone());
                locate::dump(module, src.len(), &modules, &mut out);
            }
        }
        if wants("errors") {
            writeln!(out, "-- errors").expect("write");
            for error in &errors {
                writeln!(out, "{error:#?}").expect("write");
            }
        }
        if wants("warnings") {
            writeln!(out, "-- warnings").expect("write");
            for warning in emitted.take() {
                match warning {
                    // The path and the source are the same for every warning.
                    Warning::Type { warning, .. } => writeln!(out, "{warning:#?}"),
                    other => writeln!(out, "{other:#?}"),
                }
                .expect("write");
            }
        }
    }
}
