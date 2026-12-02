//! The reference tracker's half of the differential test: reads scripts of
//! calls to `ReferenceTracker` (one call per line, scripts separated by `==`)
//! and prints what it recorded, sorted. tools/refdump.nim writes the scripts
//! and documents the format.

use std::io::{self, BufRead, Write};

use ecow::EcoString;
use gleam_core::ast::Publicity;
use gleam_core::reference::{
    EntityKind, LabelOwner, LabelSyntax, ReferenceKind, ReferenceTracker,
};
use src_span::SrcSpan;

fn span(s: &str, e: &str) -> SrcSpan {
    SrcSpan::new(s.parse().unwrap(), e.parse().unwrap())
}

fn publicity(p: &str) -> Publicity {
    match p {
        "pub" => Publicity::Public,
        "priv" => Publicity::Private,
        _ => Publicity::Internal { attribute_location: None },
    }
}

fn entity_kind(k: &str) -> EntityKind {
    let (kind, module) = k.split_once(':').unwrap_or((k, ""));
    let module: EcoString = module.into();
    match kind {
        "fn" => EntityKind::Function,
        "const" => EntityKind::Constant,
        "ctor" => EntityKind::Constructor,
        "type" => EntityKind::Type,
        "imod" => EntityKind::ImportedModule { module_name: module },
        "alias" => EntityKind::ModuleAlias { module },
        "ictor" => EntityKind::ImportedConstructor { module },
        "itype" => EntityKind::ImportedType { module },
        "ivalue" => EntityKind::ImportedValue { module },
        _ => panic!("kind {k}"),
    }
}

fn reference_kind(k: &str) -> ReferenceKind {
    let parts: Vec<&str> = k.split(':').collect();
    match parts[0] {
        "q" => ReferenceKind::Qualified {
            module_alias: parts[1].into(),
            module_location: span(parts[2], parts[3]),
        },
        "u" => ReferenceKind::Unqualified,
        "imp" => ReferenceKind::Import(span(parts[1], parts[2])),
        "def" => ReferenceKind::Definition,
        "alias" => ReferenceKind::Alias,
        _ => panic!("reference kind {k}"),
    }
}

fn owner(o: &str) -> LabelOwner {
    let parts: Vec<&str> = o.split(':').collect();
    match parts[0] {
        "r" => LabelOwner::Record { module: parts[1].into(), name: parts[2].into() },
        _ => LabelOwner::Function { module: parts[1].into(), name: parts[2].into() },
    }
}

fn run(script: &[String]) -> Vec<String> {
    let mut t = ReferenceTracker::new();
    for line in script {
        let w: Vec<&str> = line.split(' ').collect();
        match w[0] {
            "begin" => t.begin_constant(),
            "constant" => t.register_constant(w[1].into(), span(w[3], w[4]), publicity(w[2])),
            "value" => t.register_value(w[1].into(), entity_kind(w[2]), span(w[4], w[5]), publicity(w[3])),
            "type" => t.register_type(w[1].into(), entity_kind(w[2]), span(w[4], w[5]), publicity(w[3])),
            "current" => t.set_current_node(w[1].into()),
            "module" => t.register_module(
                w[1].into(),
                w[2].into(),
                span(w[3], w[4]),
                span(w[5], w[6]),
                if w.len() > 7 { Some(span(w[7], w[8])) } else { None },
            ),
            "aliased" => t.register_aliased_module(
                w[1].into(), w[2].into(), span(w[3], w[4]), span(w[5], w[6]), span(w[7], w[8]),
            ),
            "vref" => t.register_value_reference(w[1].into(), w[2].into(), &w[3].into(), span(w[4], w[5]), reference_kind(w[6])),
            "tref" => t.register_type_reference(w[1].into(), w[2].into(), &w[3].into(), span(w[4], w[5]), reference_kind(w[6])),
            "typecg" => t.register_type_reference_in_call_graph(w[1].into()),
            "modalias" => t.register_module_reference_by_alias(w[1].into()),
            "label" => t.register_label_reference(
                owner(w[1]), w[2].into(), span(w[3], w[4]),
                if w[5] == "l" { LabelSyntax::Longhand } else { LabelSyntax::Shorthand },
            ),
            "labeldef" => t.register_label_definition(
                owner(w[1]), w[2].into(), span(w[3], w[4]),
                if w[5] == "-" { None } else { Some(w[5].into()) },
            ),
            other => panic!("call {other}"),
        }
    }
    let mut out = vec![];
    let mut unused: Vec<String> = t.unused().iter().map(|(e, i)| format!("unused {e:?} {i:?}")).collect();
    unused.sort();
    out.extend(unused);
    let mut refs: Vec<String> = t.value_references.iter().map(|(k, v)| format!("value {k:?} {v:?}")).collect();
    refs.extend(t.type_references.iter().map(|(k, v)| format!("type {k:?} {v:?}")));
    refs.extend(t.module_references.iter().map(|(k, v)| format!("module {k:?} {v:?}")));
    refs.extend(t.label_references.iter().map(|(k, v)| format!("label {k:?} {v:?}")));
    refs.extend(t.label_definitions.iter().map(|(k, v)| format!("labeldef {k:?} {v:?}")));
    refs.sort();
    out.extend(refs);
    out
}

pub fn main() {
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut out = io::BufWriter::new(stdout.lock());
    let mut script: Vec<String> = vec![];
    let mut flush = |script: &mut Vec<String>, out: &mut io::BufWriter<io::StdoutLock>| {
        let lines = std::panic::catch_unwind(|| run(script)).unwrap_or_else(|_| vec!["panic".to_string()]);
        writeln!(out, "== {}", script.len()).unwrap();
        for l in lines {
            writeln!(out, "{l}").unwrap();
        }
        script.clear();
    };
    for line in stdin.lock().lines() {
        let line = line.unwrap();
        if line == "==" {
            flush(&mut script, &mut out);
        } else {
            script.push(line);
        }
    }
    if !script.is_empty() {
        flush(&mut script, &mut out);
    }
}
