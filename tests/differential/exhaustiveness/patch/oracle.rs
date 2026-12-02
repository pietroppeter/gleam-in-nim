//! Added by tests/differential/exhaustiveness/build.sh to a copy of the pinned
//! checkout (never to the checkout itself), as `exhaustiveness/oracle.rs`.
//!
//! The type checker calls `record_case` and `record_let` right after it
//! compiles a `case` or a `let` (two lines added to `type_/expression.rs`).
//! When recording is on, each call keeps, as JSON, what the case compiler was
//! given (the subject types, the typed patterns, which clauses have a guard,
//! the constructors of every custom type it may look up, and how the module
//! names them) and what it gave back (the decision tree, the reachability of
//! every pattern, the missing patterns). The port reads the first half, runs
//! its own compiler, and compares with the second.

use super::CompileCaseResult;
use crate::ast::{
    AssignName, BitArrayOption, BitArraySize, Pattern, Publicity, TypedClause, TypedPattern,
};
use crate::type_::environment::Environment;
use crate::type_::printer::NameContextInformation;
use crate::type_::{Opaque, Type, TypeVar};
use serde_json::{Value, json};
use std::cell::RefCell;
use std::collections::HashSet;
use std::sync::Arc;

thread_local! {
    static RECORDS: RefCell<Option<Vec<Value>>> = const { RefCell::new(None) };
}

/// Starts recording: every case compiled from now on is kept.
pub fn start() {
    RECORDS.with(|records| *records.borrow_mut() = Some(vec![]));
}

/// Stops recording and returns what was kept.
pub fn stop() -> Vec<Value> {
    RECORDS.with(|records| records.borrow_mut().take().unwrap_or_default())
}

fn recording() -> bool {
    RECORDS.with(|records| records.borrow().is_some())
}

fn keep(record: Value) {
    RECORDS.with(|records| {
        if let Some(records) = records.borrow_mut().as_mut() {
            records.push(record);
        }
    });
}

pub fn record_case(
    environment: &Environment<'_>,
    subject_types: &[Arc<Type>],
    clauses: &[TypedClause],
    result: &CompileCaseResult,
) {
    if !recording() {
        return;
    }
    let clauses_json: Vec<Value> = clauses
        .iter()
        .map(|clause| {
            let alternatives: Vec<Value> = std::iter::once(&clause.pattern)
                .chain(clause.alternative_patterns.iter())
                .map(|patterns| Value::Array(patterns.iter().map(pattern).collect()))
                .collect();
            json!({ "patterns": alternatives, "guard": clause.guard.is_some() })
        })
        .collect();
    let mut reachability = vec![];
    for (clause_index, clause) in clauses.iter().enumerate() {
        for pattern_index in 0..(1 + clause.alternative_patterns.len()) {
            reachability.push(json!(format!(
                "{:#?}",
                result.is_reachable(clause_index, pattern_index)
            )));
        }
    }
    keep(record(
        "case",
        environment,
        subject_types,
        clauses_json,
        reachability,
        result,
    ));
}

pub fn record_let(
    environment: &Environment<'_>,
    subject: &Arc<Type>,
    let_pattern: &TypedPattern,
    result: &CompileCaseResult,
) {
    if !recording() {
        return;
    }
    let clauses_json = vec![json!({ "patterns": [[pattern(let_pattern)]], "guard": false })];
    let reachability = vec![json!(format!("{:#?}", result.is_reachable(0, 0)))];
    keep(record(
        "let",
        environment,
        &[subject.clone()],
        clauses_json,
        reachability,
        result,
    ));
}

fn record(
    kind: &str,
    environment: &Environment<'_>,
    subject_types: &[Arc<Type>],
    clauses: Vec<Value>,
    reachability: Vec<Value>,
    result: &CompileCaseResult,
) -> Value {
    let mut seen = HashSet::new();
    let mut constructors = vec![];
    let mut names = vec![];
    let mut pending: Vec<Arc<Type>> = subject_types.to_vec();
    while let Some(type_) = pending.pop() {
        collect_types(&type_, &mut pending);
        let Some((module, name)) = type_.named_type_name() else {
            continue;
        };
        if !seen.insert((module.clone(), name.clone())) {
            continue;
        }
        let Ok(found) = environment.get_constructors_for_type(&module, &name) else {
            continue;
        };
        let mut variants = vec![];
        for variant in &found.variants {
            let parameters: Vec<Value> = variant
                .parameters
                .iter()
                .map(|parameter| {
                    pending.push(parameter.type_.clone());
                    json!({ "type": type_json(&parameter.type_), "label": parameter.label })
                })
                .collect();
            let context = match environment.names.named_constructor(&module, &variant.name) {
                NameContextInformation::Unimported(_, _) => json!("Unimported"),
                NameContextInformation::Unqualified(alias) => json!({ "Unqualified": alias }),
                NameContextInformation::Qualified(alias, _) => json!({ "Qualified": alias }),
            };
            names.push(json!({ "module": module, "name": variant.name, "context": context }));
            variants.push(json!({ "name": variant.name, "parameters": parameters }));
        }
        constructors.push(json!({
            "module": module,
            "name": name,
            "type_parameters_ids": found.type_parameters_ids,
            "opaque": matches!(found.opaque, Opaque::Opaque),
            "variants": variants,
        }));
    }

    json!({
        "kind": kind,
        "current_module": environment.current_module,
        "subjects": subject_types.iter().map(|t| type_json(t)).collect::<Vec<_>>(),
        "clauses": clauses,
        "constructors": constructors,
        "names": names,
        "expected": {
            "tree": format!("{:#?}", result.compiled_case),
            "missing": result.diagnostics.missing,
            "missing_patterns": result.missing_patterns(environment),
            "reachability": reachability,
        },
    })
}

/// The types inside a type, to look for more custom types.
fn collect_types(type_: &Arc<Type>, pending: &mut Vec<Arc<Type>>) {
    match type_.as_ref() {
        Type::Named { arguments, .. } => pending.extend(arguments.iter().cloned()),
        Type::Fn {
            arguments, return_, ..
        } => {
            pending.extend(arguments.iter().cloned());
            pending.push(return_.clone());
        }
        Type::Tuple { elements } => pending.extend(elements.iter().cloned()),
        Type::Var { type_ } => {
            if let TypeVar::Link { type_ } = &*type_.borrow() {
                pending.push(type_.clone());
            }
        }
    }
}

fn type_json(type_: &Type) -> Value {
    match type_ {
        Type::Named {
            publicity,
            package,
            module,
            name,
            arguments,
            inferred_variant,
        } => json!({ "Named": {
            "publicity": publicity_json(publicity),
            "package": package,
            "module": module,
            "name": name,
            "arguments": arguments.iter().map(|t| type_json(t)).collect::<Vec<_>>(),
            "inferred_variant": inferred_variant,
        }}),
        Type::Fn { arguments, return_ } => json!({ "Fn": {
            "arguments": arguments.iter().map(|t| type_json(t)).collect::<Vec<_>>(),
            "return": type_json(return_),
        }}),
        Type::Tuple { elements } => {
            json!({ "Tuple": elements.iter().map(|t| type_json(t)).collect::<Vec<_>>() })
        }
        Type::Var { type_ } => match &*type_.borrow() {
            TypeVar::Link { type_ } => json!({ "Link": type_json(type_) }),
            TypeVar::Unbound { id } => json!({ "Unbound": id }),
            TypeVar::Generic { id } => json!({ "Generic": id }),
        },
    }
}

fn publicity_json(publicity: &Publicity) -> Value {
    match publicity {
        Publicity::Public => json!("Public"),
        Publicity::Private => json!("Private"),
        Publicity::Internal { attribute_location } => json!({
            "Internal": attribute_location.map(|l| [l.start, l.end])
        }),
    }
}

fn pattern(pattern: &TypedPattern) -> Value {
    match pattern {
        Pattern::Int {
            location,
            value,
            int_value,
        } => json!({ "Int": {
            "location": [location.start, location.end],
            "value": value,
            "int_value": int_value.to_string(),
        }}),
        Pattern::Float { value, .. } => json!({ "Float": { "value": value } }),
        Pattern::String { value, .. } => json!({ "String": { "value": value } }),
        Pattern::Variable { name, .. } => json!({ "Variable": { "name": name } }),
        Pattern::Discard { name, .. } => json!({ "Discard": { "name": name } }),
        Pattern::Invalid { .. } => json!("Invalid"),
        Pattern::BitArraySize(size) => json!({ "BitArraySize": bit_array_size(size) }),
        Pattern::Assign { name, pattern: inner, .. } => {
            json!({ "Assign": { "name": name, "pattern": self::pattern(inner) } })
        }
        Pattern::Tuple { elements, .. } => {
            json!({ "Tuple": elements.iter().map(self::pattern).collect::<Vec<_>>() })
        }
        Pattern::List { elements, tail, .. } => json!({ "List": {
            "elements": elements.iter().map(self::pattern).collect::<Vec<_>>(),
            "tail": tail.as_ref().map(|tail| self::pattern(&tail.pattern)),
        }}),
        Pattern::Constructor {
            name,
            arguments,
            module,
            constructor,
            ..
        } => {
            let constructor = constructor.expect_ref("must be inferred");
            json!({ "Constructor": {
                "name": name,
                "module": module.as_ref().map(|(module, _)| module),
                "constructor_name": constructor.name,
                "constructor_index": constructor.constructor_index,
                "arguments": arguments.iter().map(|a| self::pattern(&a.value)).collect::<Vec<_>>(),
            }})
        }
        Pattern::BitArray { segments, .. } => {
            let segments: Vec<Value> = segments
                .iter()
                .map(|segment| {
                    json!({
                        "value": self::pattern(&segment.value),
                        "type": type_json(&segment.type_),
                        "options": segment.options.iter().map(option).collect::<Vec<_>>(),
                    })
                })
                .collect();
            json!({ "BitArray": segments })
        }
        Pattern::StringPrefix {
            left_side_string,
            left_side_assignment,
            right_side_assignment,
            ..
        } => json!({ "StringPrefix": {
            "left_side_string": left_side_string,
            "left_side_assignment": left_side_assignment.as_ref().map(|a| &a.name),
            "right_side_assignment": match right_side_assignment {
                AssignName::Variable(name) => json!({ "Variable": name }),
                AssignName::Discard(name) => json!({ "Discard": name }),
            },
        }}),
    }
}

fn option(option: &BitArrayOption<TypedPattern>) -> Value {
    match option {
        BitArrayOption::Size { value, .. } => json!({ "Size": pattern(value) }),
        BitArrayOption::Unit { value, .. } => json!({ "Unit": value }),
        BitArrayOption::Bytes { .. } => json!("Bytes"),
        BitArrayOption::Int { .. } => json!("Int"),
        BitArrayOption::Float { .. } => json!("Float"),
        BitArrayOption::Bits { .. } => json!("Bits"),
        BitArrayOption::Utf8 { .. } => json!("Utf8"),
        BitArrayOption::Utf16 { .. } => json!("Utf16"),
        BitArrayOption::Utf32 { .. } => json!("Utf32"),
        BitArrayOption::Utf8Codepoint { .. } => json!("Utf8Codepoint"),
        BitArrayOption::Utf16Codepoint { .. } => json!("Utf16Codepoint"),
        BitArrayOption::Utf32Codepoint { .. } => json!("Utf32Codepoint"),
        BitArrayOption::Signed { .. } => json!("Signed"),
        BitArrayOption::Unsigned { .. } => json!("Unsigned"),
        BitArrayOption::Big { .. } => json!("Big"),
        BitArrayOption::Little { .. } => json!("Little"),
        BitArrayOption::Native { .. } => json!("Native"),
    }
}

fn bit_array_size(size: &BitArraySize<Arc<Type>>) -> Value {
    match size {
        BitArraySize::Int { int_value, .. } => json!({ "Int": int_value.to_string() }),
        BitArraySize::Variable { name, .. } => json!({ "Variable": name }),
        BitArraySize::BinaryOperator {
            operator,
            left,
            right,
            ..
        } => json!({ "BinaryOperator": {
            "operator": format!("{operator:?}"),
            "left": bit_array_size(left),
            "right": bit_array_size(right),
        }}),
        BitArraySize::Block { inner, .. } => json!({ "Block": bit_array_size(inner) }),
    }
}
