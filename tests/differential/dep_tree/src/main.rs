// Reads graphs from stdin, one per line: `name:dep,dep name:dep ...` (a module
// with no deps is `name:`). Prints, per graph, `ok a b c` or `cycle a b c`.
#[path = "../../../../reference/gleam/compiler-core/src/dep_tree.rs"]
mod dep_tree;

use ecow::EcoString;
use std::io::BufRead;

fn main() {
    for line in std::io::stdin().lock().lines() {
        let line = line.unwrap();
        let inputs: Vec<(EcoString, Vec<EcoString>)> = line
            .split(' ')
            .filter(|s| !s.is_empty())
            .map(|m| {
                let (name, deps) = m.split_once(':').unwrap();
                let deps = deps.split(',').filter(|d| !d.is_empty()).map(EcoString::from).collect();
                (EcoString::from(name), deps)
            })
            .collect();
        match dep_tree::toposort_deps(inputs) {
            Ok(order) => println!("ok {}", order.join(" ")),
            Err(dep_tree::Error::Cycle(c)) => println!("cycle {}", c.join(" ")),
        }
    }
}
