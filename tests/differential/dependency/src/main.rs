// Differential test driver: reads one package universe per line, as JSON, asks
// upstream's `resolve_versions` to pick versions, and prints the answer on one
// line: `ok name=version ...` (sorted by name) or `error` and the JSON string of
// the error as `gleam` would print it. The Nim port answers the same lines.
//
// A universe:
//   {"root": "app",
//    "requirements": [["name", "range"], ...],          gleam.toml, in order
//    "locked": {"name": "version"},                     manifest.toml
//    "packages": {"name": [{"version": "1.0.0", "retired": false,
//                           "requirements": [["name", "range", optional], ...]}]}}
use ecow::EcoString;
use gleam_core::dependency::{PackageFetchError, PackageFetcher, resolve_versions};
use hexpm::version::{Range, Version};
use hexpm::{Dependency, Package, Release, RetirementReason, RetirementStatus};
use serde_json::Value;
use std::collections::HashMap;
use std::io::{self, BufRead, Write};
use std::rc::Rc;

struct Remote {
    packages: HashMap<String, Rc<Package>>,
}

impl PackageFetcher for Remote {
    fn get_dependencies(&self, package: &str) -> Result<Rc<Package>, PackageFetchError> {
        self.packages
            .get(package)
            .map(Rc::clone)
            .ok_or(PackageFetchError::NotFoundError(package.to_string()))
    }
}

fn text(value: &Value) -> &str {
    value.as_str().expect("a string")
}

fn remote(universe: &Value) -> Remote {
    let mut packages = HashMap::new();
    for (name, releases) in universe["packages"].as_object().expect("packages") {
        let releases = releases
            .as_array()
            .expect("releases")
            .iter()
            .map(|release| Release {
                version: Version::parse(text(&release["version"])).expect("a version"),
                requirements: release["requirements"]
                    .as_array()
                    .expect("requirements")
                    .iter()
                    .map(|requirement| {
                        (
                            text(&requirement[0]).to_string(),
                            Dependency {
                                requirement: Range::new(text(&requirement[1]).to_string()).expect("a range"),
                                optional: requirement[2].as_bool().expect("optional"),
                                app: None,
                                repository: None,
                            },
                        )
                    })
                    .collect(),
                retirement_status: release["retired"].as_bool().expect("retired").then(|| RetirementStatus {
                    reason: RetirementReason::Security,
                    message: "it's bad".into(),
                }),
                outer_checksum: vec![1, 2, 3],
                security_advisories: vec![],
                meta: (),
            })
            .collect();
        let package = Package {
            name: name.clone(),
            repository: "hexpm".into(),
            releases,
            advisories: vec![],
        };
        let _ = packages.insert(name.clone(), Rc::new(package));
    }
    Remote { packages }
}

fn answer(universe: &Value) -> String {
    let remote = remote(universe);
    let locked: HashMap<EcoString, Version> = universe["locked"]
        .as_object()
        .expect("locked")
        .iter()
        .map(|(name, version)| (name.as_str().into(), Version::parse(text(version)).expect("a version")))
        .collect();
    let requirements: Vec<(EcoString, Range)> = universe["requirements"]
        .as_array()
        .expect("requirements")
        .iter()
        .map(|requirement| {
            (
                text(&requirement[0]).into(),
                Range::new(text(&requirement[1]).to_string()).expect("a range"),
            )
        })
        .collect();
    match resolve_versions(
        &remote,
        HashMap::new(),
        text(&universe["root"]).into(),
        requirements.into_iter(),
        &locked,
    ) {
        Ok(versions) => {
            let mut versions: Vec<String> = versions
                .into_iter()
                .map(|(name, version)| format!("{name}={version}"))
                .collect();
            versions.sort();
            format!("ok {}", versions.join(" "))
        }
        Err(error) => format!("error {}", Value::String(any_order(error.pretty_string()))),
    }
}

/// One of upstream's messages ends with a list of package names that comes out
/// of a hash set, in an order that changes from run to run. Sort it, so that
/// the same answer is the same text.
fn any_order(message: String) -> String {
    if !message.contains("The conflicting packages are:") {
        return message;
    }
    let mut lines: Vec<&str> = message.split('\n').collect();
    let first = lines.iter().position(|line| line.starts_with("- ")).expect("a list");
    let last = lines.iter().rposition(|line| line.starts_with("- ")).expect("a list");
    lines[first..=last].sort();
    lines.join("\n")
}

fn main() {
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut out = io::BufWriter::new(stdout.lock());
    for line in stdin.lock().lines() {
        let line = line.unwrap();
        let universe: Value = serde_json::from_str(&line).expect("a universe in JSON");
        writeln!(out, "{}", answer(&universe)).unwrap();
    }
}
