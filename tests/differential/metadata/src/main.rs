//! The Rust half of tools/metadatacheck.nim.
//!
//! `schema`: the serde shape of `ModuleInterface`, every type it holds, as
//! JSON (serde-reflection), so the Nim walker can be checked against it.
//! `same A B`: decodes two `.cache` files with the reference's own
//! `bitcode::deserialize` and says whether the interfaces are equal.
use gleam_core::type_::ModuleInterface;
use serde_reflection::{Samples, Tracer, TracerConfig};
use std::io::Write;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("schema") => std::thread::Builder::new()
            .stack_size(1 << 30)
            .spawn(schema)
            .unwrap()
            .join()
            .unwrap(),
        Some("same") => {
            let mut out = std::io::stdout().lock();
            for pair in args[2..].chunks(2) {
                let a = std::fs::read(&pair[0]).expect("read a");
                let b = std::fs::read(&pair[1]).expect("read b");
                let a: Result<ModuleInterface, _> = bitcode::deserialize(&a);
                let b: Result<ModuleInterface, _> = bitcode::deserialize(&b);
                let verdict = match (a, b) {
                    (Ok(a), Ok(b)) if a == b => "SAME".to_string(),
                    (Ok(a), Ok(b)) => format!("DIFF\n{a:#?}\n----\n{b:#?}"),
                    (Err(e), _) => format!("ERROR a: {e}"),
                    (_, Err(e)) => format!("ERROR b: {e}"),
                };
                writeln!(out, "{} {}", pair[1], verdict).unwrap();
            }
        }
        _ => eprintln!("usage: metadata-driver schema | same A B [A B ...]"),
    }
}

fn schema() {
    let mut tracer = Tracer::new(
        // A version is a string to serde, and it must parse.
        TracerConfig::default()
            .default_borrowed_str_value("1.0.0")
            .default_string_value("1.0.0".into()),
    );
    let samples = Samples::new();
    use gleam_core::ast::{Layer, Publicity, TodoKind};
    use gleam_core::build::Origin;
    use gleam_core::reference::*;
    use gleam_core::type_::error::*;
    use gleam_core::type_::*;
    // Each enum is traced until all its variants are known; an enum met
    // inside another is traced by name too, a few rounds, as new ones show up.
    macro_rules! t {
        ($($t:ty),*) => {$(
            tracer.trace_type::<$t>(&samples).unwrap();
        )*};
    }
    for _ in 0..40 {
        t!(Type, TypeVar, TypeConstructor, TypeAliasConstructor, AccessorsMap,
           TypeVariantConstructors, ValueConstructor, Warning, References, ModuleInterface,
           AssertImpossiblePattern, Deprecation, EmptyListCheckKind,
           FeatureKind, LabelOwner, LabelSyntax, Layer, LiteralCollectionKind,
           ModuleNameReference, Opaque, Origin, PanicPosition, Publicity, ReferenceKind,
           TodoKind, TodoOrPanic, gleam_core::ast::TypedConstant, gleam_core::ast::BinOp, gleam_core::ast::BitArrayOption<gleam_core::ast::TypedConstant>, gleam_core::ast::ImplicitCallArgOrigin, gleam_core::exhaustiveness::ImpossibleBitArraySegmentPattern, gleam_core::analyse::Inferred<FieldMap>, UnreachablePatternReason, ValueConstructorVariant,
           VariableDeclaration, VariableSyntax);
    }
    if std::env::var("SCHEMA_CHECK").is_ok() {
        // Every enum but `ComparisonOutcome` must be complete.
        eprintln!("{:?}", tracer.registry().err());
        return;
    }
    // Three enums live in private modules, so the tracer only meets them
    // inside others and learns their first variant. The rest are written
    // here from their definitions (type_/expression.rs, ast/typed.rs).
    let mut registry = tracer.registry_unchecked();
    let private: serde_json::Value = serde_json::json!({
        "ComparisonOutcome": {"ENUM": {"0": {"AlwaysFails": "UNIT"}, "1": {"AlwaysSucceeds": "UNIT"}}},
        "Purity": {"ENUM": {
            "0": {"Pure": "UNIT"}, "1": {"TrustedPure": "UNIT"}, "2": {"Impure": "UNIT"}, "3": {"Unknown": "UNIT"}
        }},
        "InvalidExpression": {"ENUM": {
            "0": {"ModuleSelect": {"STRUCT": [{"module_name": "STR"}, {"label": "STR"}]}},
            "1": {"UnknownVariable": {"STRUCT": [{"name": "STR"}]}}
        }}
    });
    for (name, format) in private.as_object().unwrap() {
        let format: serde_reflection::ContainerFormat = serde_json::from_value(format.clone()).unwrap();
        let traced = registry.insert(name.clone(), format.clone()).expect(name);
        // What the tracer learnt must agree with what is written here.
        let (serde_reflection::ContainerFormat::Enum(t), serde_reflection::ContainerFormat::Enum(f)) =
            (traced, format)
        else {
            panic!("{name}")
        };
        for (i, v) in t {
            let known = f.iter().any(|(j, w)| w.name == v.name && (*j == i || i > u32::MAX / 2));
            assert!(known, "{name}::{}", v.name);
        }
    }
    println!("{}", serde_json::to_string_pretty(&registry).unwrap());
}
