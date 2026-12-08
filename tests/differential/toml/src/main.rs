//! Reads one TOML document per line of stdin (hex encoded) and prints, per document, one line
//! with what toml_parser makes of it: tokens, events, the decoded keys and scalars, and every
//! error, in the order reported. The Nim driver (../driver.nim) prints the same for the port.
use std::io::{BufRead, Write};

use toml_parser::decoder::ScalarKind;
use toml_parser::parser::{Event, EventKind, RecursionGuard, ValidateWhitespace};
use toml_parser::{Expected, ParseError, Source, Span};

fn esc(s: &str) -> String {
    let mut out = String::new();
    for c in s.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '|' => out.push_str("\\p"),
            _ => out.push(c),
        }
    }
    out
}

fn span(s: Span) -> String {
    format!("{}-{}", s.start(), s.end())
}

fn opt_span(s: Option<Span>) -> String {
    s.map(span).unwrap_or_else(|| "-".to_owned())
}

fn error(e: &ParseError) -> String {
    let expected = match e.expected() {
        None => "-".to_owned(),
        Some(list) => list
            .iter()
            .map(|x| match x {
                Expected::Literal(s) => format!("L:{}", esc(s)),
                Expected::Description(s) => format!("D:{}", esc(s)),
                _ => "?".to_owned(),
            })
            .collect::<Vec<_>>()
            .join(","),
    };
    format!(
        "{}|{}|[{}]|{}",
        esc(e.description()),
        opt_span(e.context()),
        expected,
        opt_span(e.unexpected())
    )
}

fn scalar_kind(k: ScalarKind) -> String {
    match k {
        ScalarKind::String => "string".to_owned(),
        ScalarKind::Boolean(b) => format!("bool:{b}"),
        ScalarKind::DateTime => "datetime".to_owned(),
        ScalarKind::Float => "float".to_owned(),
        ScalarKind::Integer(r) => format!("int:{}", r.value()),
    }
}

fn kind_name(k: EventKind) -> String {
    format!("{k:?}")
}

fn answer(input: &str) -> String {
    let source = Source::new(input);
    let tokens = source.lex().into_vec();
    let toks: Vec<String> = tokens
        .iter()
        .map(|t| format!("{:?}:{}", t.kind(), span(t.span())))
        .collect();

    let mut errors: Vec<ParseError> = Vec::new();
    let mut events: Vec<Event> = Vec::new();
    {
        let mut receiver = ValidateWhitespace::new(&mut events, source);
        let mut receiver = RecursionGuard::new(&mut receiver, 80);
        toml_parser::parser::parse_document(&tokens, &mut receiver, &mut errors);
    }
    let evs: Vec<String> = events
        .iter()
        .map(|e| {
            let enc = e.encoding().map(|x| format!("{x:?}")).unwrap_or_else(|| "-".to_owned());
            format!("{}:{}:{}", kind_name(e.kind()), enc, span(e.span()))
        })
        .collect();

    let mut decoded = Vec::new();
    for e in &events {
        let raw = source.get(e).expect("event spans are valid");
        match e.kind() {
            EventKind::SimpleKey => {
                let mut out = String::new();
                raw.decode_key(&mut out, &mut errors);
                decoded.push(format!("k:{}", esc(&out)));
            }
            EventKind::Scalar => {
                let mut out = String::new();
                let kind = raw.decode_scalar(&mut out, &mut errors);
                decoded.push(format!("{}:{}", scalar_kind(kind), esc(&out)));
            }
            _ => {}
        }
    }
    let errs: Vec<String> = errors.iter().map(error).collect();
    format!(
        "T {}\tE {}\tD {}\tX {}",
        toks.join(" "),
        evs.join(" "),
        decoded.join("|"),
        errs.join(" ")
    )
}

fn de_value(v: &toml::de::DeValue<'_>) -> String {
    use toml::de::DeValue;
    match v {
        DeValue::String(s) => format!("s:{}", esc(s)),
        DeValue::Integer(i) => format!("i{}:{}", i.radix(), esc(i.as_str())),
        DeValue::Float(f) => format!("f:{}", esc(f.as_str())),
        DeValue::Boolean(b) => format!("b:{b}"),
        DeValue::Datetime(d) => format!("d:{d}"),
        DeValue::Array(a) => {
            let items: Vec<String> = a
                .iter()
                .map(|x| format!("{}@{}-{}", de_value(x.get_ref()), x.span().start, x.span().end))
                .collect();
            format!("[{}]", items.join(", "))
        }
        DeValue::Table(t) => de_table(t),
    }
}

fn de_table(t: &toml::de::DeTable<'_>) -> String {
    let items: Vec<String> = t
        .iter()
        .map(|(k, x)| {
            format!(
                "{}@{}-{}={}@{}-{}",
                esc(k.get_ref()),
                k.span().start,
                k.span().end,
                de_value(x.get_ref()),
                x.span().start,
                x.span().end
            )
        })
        .collect();
    format!("{{{}}}", items.join(", "))
}

/// What the crate toml makes of a document: the table, every error as `Display` prints it, and
/// the first error alone (what `toml::from_str` reports).
fn answer_de(input: &str) -> String {
    let (table, errors) = toml::de::DeTable::parse_recoverable(input);
    let errs: Vec<String> = errors.iter().map(|e| esc(&e.to_string())).collect();
    let first = match toml::de::DeTable::parse(input) {
        Ok(_) => "ok".to_owned(),
        Err(e) => esc(&e.to_string()),
    };
    format!(
        "V {}@{}-{}\tE {}\tF {}",
        de_table(table.get_ref()),
        table.span().start,
        table.span().end,
        errs.join(" | "),
        first
    )
}

fn unhex(s: &str) -> Vec<u8> {
    (0..s.len() / 2)
        .map(|i| u8::from_str_radix(&s[2 * i..2 * i + 2], 16).unwrap())
        .collect()
}

fn main() {
    let stdin = std::io::stdin();
    let stdout = std::io::stdout();
    let mut out = std::io::BufWriter::new(stdout.lock());
    let de = std::env::args().nth(1).as_deref() == Some("de");
    for line in stdin.lock().lines() {
        let line = line.unwrap();
        let bytes = unhex(line.trim_end());
        let line = match String::from_utf8(bytes) {
            Ok(text) if de => answer_de(&text),
            Ok(text) => answer(&text),
            Err(_) => "not utf-8".to_owned(),
        };
        writeln!(out, "{line}").unwrap();
    }
}
