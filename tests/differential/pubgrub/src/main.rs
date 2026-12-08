//! Reads package universes (see generate.nim for the format) from stdin,
//! resolves each with pubgrub's OfflineDependencyProvider, and prints the
//! solution or the derivation tree, before and after `collapse_no_versions`.
//! driver.nim prints the same for the Nim translation.

use std::collections::HashSet;
use std::convert::Infallible;
use std::io::{self, BufRead, Write};
use std::ops::Bound;

use pubgrub::{
    Dependencies, DependencyProvider, DerivationTree, External, OfflineDependencyProvider,
    PackageResolutionStatistics, PubGrubError, Range, resolve,
};

type R = Range<u32>;

/// The crate's OfflineDependencyProvider, with some versions unavailable.
struct Provider {
    offline: OfflineDependencyProvider<String, R>,
    unavailable: HashSet<(String, u32)>,
}

impl DependencyProvider for Provider {
    type P = String;
    type V = u32;
    type VS = R;
    type M = String;
    type Err = Infallible;
    type Priority = <OfflineDependencyProvider<String, R> as DependencyProvider>::Priority;

    fn prioritize(&self, p: &String, r: &R, s: &PackageResolutionStatistics) -> Self::Priority {
        self.offline.prioritize(p, r, s)
    }

    fn choose_version(&self, p: &String, r: &R) -> Result<Option<u32>, Infallible> {
        self.offline.choose_version(p, r)
    }

    fn get_dependencies(&self, p: &String, v: &u32) -> Result<Dependencies<String, R, String>, Infallible> {
        if self.unavailable.contains(&(p.clone(), *v)) {
            return Ok(Dependencies::Unavailable(format!("{p}@{v} is retired")));
        }
        self.offline.get_dependencies(p, v)
    }
}

fn bound(text: &str) -> Bound<u32> {
    match &text[..1] {
        "u" => Bound::Unbounded,
        "i" => Bound::Included(text[1..].parse().unwrap()),
        "e" => Bound::Excluded(text[1..].parse().unwrap()),
        _ => panic!("bad bound {text}"),
    }
}

fn range(text: &str) -> R {
    if text == "0" {
        return R::empty();
    }
    text.split('|').fold(R::empty(), |acc, segment| {
        let (lower, upper) = segment.split_once('-').unwrap();
        acc.union(&R::from_range_bounds((bound(lower), bound(upper))))
    })
}

fn tree(t: &DerivationTree<String, R, String>, depth: usize, out: &mut String) {
    let indent = "  ".repeat(depth);
    match t {
        DerivationTree::External(e) => {
            let kind = match e {
                External::NotRoot(..) => "not_root",
                External::NoVersions(..) => "no_versions",
                External::FromDependencyOf(..) => "from_dependency_of",
                External::Custom(..) => "custom",
            };
            out.push_str(&format!("{indent}{kind}: {e}\n"));
        }
        DerivationTree::Derived(d) => {
            let terms: Vec<String> = d.terms.iter().map(|(p, t)| format!("{p} {t}")).collect();
            out.push_str(&format!(
                "{indent}derived {:?}: {}\n",
                d.shared_id,
                terms.join("; ")
            ));
            tree(&d.cause1, depth + 1, out);
            tree(&d.cause2, depth + 1, out);
        }
    }
}

fn main() {
    let stdin = io::stdin();
    let mut out = io::BufWriter::new(io::stdout());
    let mut provider = Provider {
        offline: OfflineDependencyProvider::new(),
        unavailable: HashSet::new(),
    };
    let mut root: Option<(String, u32)> = None;
    for line in stdin.lock().lines() {
        let line = line.unwrap();
        let mut words = line.split(' ');
        match words.next().unwrap() {
            "root" => {
                let name = words.next().unwrap().to_string();
                let version = words.next().unwrap().parse().unwrap();
                root = Some((name, version));
            }
            "end" => {
                let (name, version) = root.take().unwrap();
                let mut text = String::new();
                match resolve(&provider, name, version) {
                    Ok(solution) => {
                        let parts: Vec<String> =
                            solution.iter().map(|(p, v)| format!("{p}={v}")).collect();
                        text.push_str(&format!("ok {}\n", parts.join(" ")));
                    }
                    Err(PubGrubError::NoSolution(mut t)) => {
                        text.push_str("no solution\n");
                        tree(&t, 1, &mut text);
                        let mut packages: Vec<&String> = t.packages().into_iter().collect();
                        packages.sort();
                        let names: Vec<&str> = packages.iter().map(|p| p.as_str()).collect();
                        text.push_str(&format!("packages {}\n", names.join(" ")));
                        t.collapse_no_versions();
                        text.push_str("collapsed\n");
                        tree(&t, 1, &mut text);
                    }
                    Err(other) => text.push_str(&format!("error {other}\n")),
                }
                text.push_str("--\n");
                out.write_all(text.as_bytes()).unwrap();
                provider = Provider {
                    offline: OfflineDependencyProvider::new(),
                    unavailable: HashSet::new(),
                };
            }
            name => {
                let version: u32 = words.next().unwrap().parse().unwrap();
                if line.ends_with(" !") {
                    provider.offline.add_dependencies(name.to_string(), version, []);
                    provider.unavailable.insert((name.to_string(), version));
                    continue;
                }
                let deps: Vec<(String, R)> = words
                    .map(|word| {
                        let (dep, spec) = word.split_once('=').unwrap();
                        (dep.to_string(), range(spec))
                    })
                    .collect();
                provider.offline.add_dependencies(name.to_string(), version, deps);
            }
        }
    }
}
