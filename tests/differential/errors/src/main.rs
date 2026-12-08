//! The errors oracle: the error and warning values of the reference type
//! checker, and the messages it prints for them.
//!
//! Usage: errors-driver FILE
//!
//! Each line of FILE is a JSON object: `{"name": ..., "kind": ..., "src": ...,
//! "deps": [[package, module, src], ...]}`, one test of upstream's type checker
//! tests, run as its macro runs it. `kind` is
//!
//!   module            `assert_module_error!`, `assert_warning!` (target Erlang)
//!   js_module         `assert_js_module_error!`, `assert_js_warning!`
//!   internal_module   `assert_internal_module_error!`
//!   statements        `assert_error!`: statements, typed alone
//!   build_warnings    the warnings of the build (`EmptyModule`, `InvalidSource`),
//!                     made directly for a module named `src`
//!
//! Optional fields: `gleam_version`, a version V for the tests that give the
//! package the Gleam version range `>= V` (`assert_warnings_with_gleam_version!`);
//! and, for cases written by hand, `module` (the module's name, `themodule` by
//! default), `origin` (`src`, `test` or `dev`, of the module) and a fourth
//! field of a dependency, its origin.
//!
//! For each line it prints one JSON object with the name and, when there are
//! type errors, `errors` (`{:#?}` of them), `names` (the names they are printed
//! with, `Names::oracle_dump`) and `pretty` (the message, as the tests print
//! it); `warnings`, a list of `[debug, pretty]`; or `failure` if a module does
//! not parse or a dependency does not type check.

use gleam_core::build::{Origin, Target};
use gleam_core::type_::errors_oracle::{self, Recorded};
use serde_json::{Value, json};
use std::io::Write;

fn main() {
    let file = std::env::args().nth(1).expect("usage: errors-driver FILE");
    let text = std::fs::read_to_string(file).expect("read cases file");
    let stdout = std::io::stdout();
    let mut out = std::io::BufWriter::new(stdout.lock());
    for line in text.lines().filter(|line| !line.trim().is_empty()) {
        let case: Value = serde_json::from_str(line).expect("a JSON line");
        let src = case["src"].as_str().expect("src");
        let origin = |value: &Value| match value.as_str() {
            None | Some("src") => Origin::Src,
            Some("test") => Origin::Test,
            Some("dev") => Origin::Dev,
            Some(other) => panic!("unknown origin {other}"),
        };
        let deps: Vec<(String, String, String, Origin)> = case["deps"]
            .as_array()
            .map(|deps| {
                deps.iter()
                    .map(|dep| {
                        let part = |i: usize| dep[i].as_str().expect("dep").to_string();
                        (part(0), part(1), part(2), origin(&dep[3]))
                    })
                    .collect()
            })
            .unwrap_or_default();
        let module_name = case["module"].as_str().unwrap_or("themodule");
        let module_origin = origin(&case["origin"]);
        let gleam_version = case["gleam_version"].as_str().map(|version| {
            let parts: Vec<u32> = version.split('.').map(|part| part.parse().expect("version")).collect();
            (parts[0], parts[1], parts[2])
        });
        let run = || -> Recorded {
            match case["kind"].as_str().expect("kind") {
                "module" => {
                    errors_oracle::module(
                    module_name,
                    module_origin,
                    src,
                    &deps,
                    Target::Erlang,
                    gleam_version.clone(),
                )
                }
                "js_module" => errors_oracle::module(
                    module_name,
                    module_origin,
                    src,
                    &deps,
                    Target::JavaScript,
                    gleam_version.clone(),
                ),
                "internal_module" => errors_oracle::module(
                    "thepackage/internal/themodule",
                    module_origin,
                    src,
                    &deps,
                    Target::Erlang,
                    None,
                ),
                "statements" => errors_oracle::statements(src),
                "build_warnings" => errors_oracle::build_warnings(src),
                other => panic!("unknown kind {other}"),
            }
        };
        let result = match std::panic::catch_unwind(run) {
            Ok(recorded) => {
                let mut result = json!({ "name": case["name"] });
                if let Some(failure) = recorded.failure {
                    result["failure"] = json!(failure);
                }
                if let Some(errors) = recorded.errors {
                    result["errors"] = json!(errors);
                    result["names"] = json!(recorded.names);
                    result["pretty"] = json!(recorded.pretty);
                }
                result["warnings"] = json!(recorded.warnings);
                result
            }
            Err(_) => json!({ "name": case["name"], "failure": "panic" }),
        };
        writeln!(out, "{result}").expect("write");
    }
}
