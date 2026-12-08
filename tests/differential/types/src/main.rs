//! Reads cases of types, one per line, and prints what upstream's functions on
//! `Type` answer for them, one line per case. tools/typecheck.nim writes the
//! cases and asks the Nim port the same questions.
//!
//! A case is `CELLS ; A ; B ; INDEX`. CELLS defines the type variables, in
//! order: `unbound ID`, `generic ID` or `link TYPE`, separated by `,`. A
//! type is written in prefix form:
//!
//!   named PUBLICITY PACKAGE MODULE NAME VARIANT COUNT ARGUMENT...
//!   fn COUNT ARGUMENT... RETURN
//!   tuple COUNT ELEMENT...
//!   var K                     the K-th cell, shared by every `var K`
//!
//! PUBLICITY is `pub`, `priv`, `int` or `int@START-END`; PACKAGE is `-` for
//! the empty name; VARIANT is `-` or a number.

use std::cell::RefCell;
use std::io::{self, BufRead, Write};
use std::sync::Arc;

use ecow::EcoString;
use gleam_core::ast::Publicity;
use gleam_core::type_::error::{FunctionsMismatchReason, UnifyError, UnifyErrorSituation};
use gleam_core::type_::{Type, TypeVar, collapse_links, generalise, unify};
use src_span::SrcSpan;

struct Reader<'a> {
    tokens: Vec<&'a str>,
    at: usize,
}

impl<'a> Reader<'a> {
    fn next(&mut self) -> &'a str {
        let token = self.tokens[self.at];
        self.at += 1;
        token
    }

    fn number(&mut self) -> usize {
        self.next().parse().unwrap()
    }

    fn type_(&mut self, cells: &[Arc<RefCell<TypeVar>>]) -> Arc<Type> {
        match self.next() {
            "named" => {
                let publicity = match self.next() {
                    "pub" => Publicity::Public,
                    "priv" => Publicity::Private,
                    "int" => Publicity::Internal { attribute_location: None },
                    other => {
                        let (start, end) = other.strip_prefix("int@").unwrap().split_once('-').unwrap();
                        Publicity::Internal {
                            attribute_location: Some(SrcSpan::new(start.parse().unwrap(), end.parse().unwrap())),
                        }
                    }
                };
                let package = match self.next() {
                    "-" => EcoString::new(),
                    other => other.into(),
                };
                let module: EcoString = self.next().into();
                let name: EcoString = self.next().into();
                let inferred_variant = match self.next() {
                    "-" => None,
                    other => Some(other.parse().unwrap()),
                };
                let count = self.number();
                let arguments = (0..count).map(|_| self.type_(cells)).collect();
                Arc::new(Type::Named { publicity, package, module, name, arguments, inferred_variant })
            }
            "fn" => {
                let count = self.number();
                let arguments = (0..count).map(|_| self.type_(cells)).collect();
                let return_ = self.type_(cells);
                Arc::new(Type::Fn { arguments, return_ })
            }
            "tuple" => {
                let count = self.number();
                let elements = (0..count).map(|_| self.type_(cells)).collect();
                Arc::new(Type::Tuple { elements })
            }
            "var" => {
                let k = self.number();
                Arc::new(Type::Var { type_: cells[k].clone() })
            }
            other => panic!("unknown type {other}"),
        }
    }
}

fn show(type_: &Type) -> String {
    match type_ {
        Type::Named { publicity, package, module, name, arguments, inferred_variant } => {
            let publicity = show_publicity(publicity);
            let variant = match inferred_variant {
                None => "-".to_string(),
                Some(v) => v.to_string(),
            };
            format!("{package}.{module}.{name}<{publicity},{variant}>({})", shows(arguments))
        }
        Type::Fn { arguments, return_ } => format!("fn({}) -> {}", shows(arguments), show(return_)),
        Type::Tuple { elements } => format!("#({})", shows(elements)),
        Type::Var { type_ } => match &*type_.borrow() {
            TypeVar::Unbound { id } => format!("?{id}"),
            TypeVar::Generic { id } => format!("g{id}"),
            TypeVar::Link { type_ } => format!("^{}", show(type_)),
        },
    }
}

fn show_publicity(publicity: &Publicity) -> String {
    match publicity {
        Publicity::Public => "pub".to_string(),
        Publicity::Private => "priv".to_string(),
        Publicity::Internal { attribute_location: None } => "int".to_string(),
        Publicity::Internal { attribute_location: Some(span) } => {
            format!("int@{}-{}", span.start, span.end)
        }
    }
}

fn shows(types: &[Arc<Type>]) -> String {
    types.iter().map(|t| show(t)).collect::<Vec<_>>().join(", ")
}

fn show_unify(result: &Result<(), UnifyError>) -> String {
    match result {
        Ok(()) => "ok".to_string(),
        Err(UnifyError::RecursiveType) => "recursive".to_string(),
        Err(UnifyError::CouldNotUnify { expected, given, situation }) => {
            let situation = match situation {
                None => "none".to_string(),
                Some(UnifyErrorSituation::FunctionsMismatch { reason }) => match reason {
                    FunctionsMismatchReason::Results { expected, given } => {
                        format!("results {} / {}", show(expected), show(given))
                    }
                    FunctionsMismatchReason::Arity { expected, given } => {
                        format!("arity {expected} / {given}")
                    }
                    FunctionsMismatchReason::Argument { expected, given, position } => {
                        format!("argument {} / {} / {position}", show(expected), show(given))
                    }
                },
                Some(other) => format!("other {other:?}"),
            };
            format!("could not unify {} / {} / {situation}", show(expected), show(given))
        }
        Err(other) => format!("other {other:?}"),
    }
}

fn opt(value: Option<String>) -> String {
    value.unwrap_or_else(|| "none".to_string())
}

mod refs;

fn main() {
    if std::env::args().nth(1).as_deref() == Some("refs") {
        std::panic::set_hook(Box::new(|_| {}));
        return refs::main();
    }
    if std::env::args().nth(1).as_deref() == Some("edit") {
        // One case per line: `a<TAB>b<TAB>limit`; the answer is the distance or `-`.
        let mut out = io::BufWriter::new(io::stdout().lock());
        for line in io::stdin().lock().lines() {
            let line = line.unwrap();
            let parts: Vec<&str> = line.split('\t').collect();
            let limit: usize = parts[2].parse().unwrap();
            match gleam_core::error::edit_distance(parts[0], parts[1], limit) {
                Some(d) => writeln!(out, "{d}").unwrap(),
                None => writeln!(out, "-").unwrap(),
            }
        }
        return;
    }
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut out = io::BufWriter::new(stdout.lock());
    for line in stdin.lock().lines() {
        let line = line.unwrap();
        let parts: Vec<&str> = line.split(" ; ").collect();
        let mut cells: Vec<Arc<RefCell<TypeVar>>> = vec![];
        for cell in parts[0].split(" , ").filter(|c| !c.is_empty()) {
            let mut reader = Reader { tokens: cell.split(' ').collect(), at: 0 };
            let variable = match reader.next() {
                "unbound" => TypeVar::Unbound { id: reader.number() as u64 },
                "generic" => TypeVar::Generic { id: reader.number() as u64 },
                "link" => TypeVar::Link { type_: reader.type_(&cells) },
                other => panic!("unknown cell {other}"),
            };
            cells.push(Arc::new(RefCell::new(variable)));
        }
        let read = |text: &str| Reader { tokens: text.split(' ').collect(), at: 0 }.type_(&cells);
        let a = read(parts[1]);
        let b = read(parts[2]);
        let index: u16 = parts[3].parse().unwrap();

        let mut answers: Vec<String> = vec![];
        answers.push(a.is_result_constructor().to_string());
        answers.push(a.is_result().to_string());
        answers.push(a.is_named().to_string());
        answers.push(opt(a.result_ok_type().map(|t| show(&t))));
        answers.push(opt(a.result_types().map(|(o, e)| format!("{} / {}", show(&o), show(&e)))));
        answers.push(a.is_unbound().to_string());
        answers.push(a.is_variable().to_string());
        answers.push(opt(a.return_type().map(|t| show(&t))));
        answers.push(opt(a.fn_types().map(|(args, r)| format!("{} -> {}", shows(&args), show(&r)))));
        answers.push(opt(a.tuple_types().map(|ts| shows(&ts))));
        answers.push(opt(a.constructor_types().map(|ts| shows(&ts))));
        answers.push(opt(a.list_type().map(|t| show(&t))));
        answers.push(a.is_nil().to_string());
        answers.push(a.is_bit_array().to_string());
        answers.push(a.is_utf_codepoint().to_string());
        answers.push(a.is_bool().to_string());
        answers.push(a.is_int().to_string());
        answers.push(a.is_float().to_string());
        answers.push(a.is_string().to_string());
        answers.push(a.is_list().to_string());
        answers.push(opt(a.named_type_name().map(|(m, n)| format!("{m}.{n}"))));
        answers.push(opt(a.named_type_information().map(|(m, n, ts)| format!("{m}.{n}({})", shows(&ts)))));
        answers.push(opt(a.named_type_name_and_package().map(|(p, m, n)| format!("{p}.{m}.{n}"))));
        answers.push(opt(a.custom_type_inferred_variant().map(|v| v.to_string())));
        answers.push(opt(a.find_private_type().map(|t| show(&t))));
        answers.push(opt(a.find_internal_type().map(|t| show(&t))));
        answers.push(opt(a.fn_arity().map(|n| n.to_string())));
        answers.push(opt(a.named_type_publicity().map(|p| show_publicity(&p))));
        answers.push(a.same_as(&b).to_string());
        answers.push(b.same_as(&a).to_string());
        answers.push(a.same_as(&a).to_string());
        answers.push(show(&collapse_links(a.clone())));
        answers.push(show(&generalise(a.clone())));

        let mut set = a.clone();
        Arc::make_mut(&mut set).set_custom_type_variant(index);
        answers.push(format!("{} / {} / {}", show(&set), show(&a), show(&b)));
        let mut general = b.clone();
        Arc::make_mut(&mut general).generalise_custom_type_variant();
        answers.push(format!("{} / {} / {}", show(&general), show(&a), show(&b)));

        // Unification changes the variables: last.
        let unified = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| unify(a.clone(), b.clone())));
        match unified {
            Ok(result) => answers.push(format!("{} / {} / {}", show_unify(&result), show(&a), show(&b))),
            Err(_) => answers.push("panic".to_string()),
        }

        writeln!(out, "{}", answers.join(" | ")).unwrap();
    }
}
