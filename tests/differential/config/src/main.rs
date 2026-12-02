// Prints what the reference compiler reads from a gleam.toml or manifest.toml:
// `OK <json>` or `ERR <the error's Display>`, one line per document, the
// documents given hex-encoded, one per line, on stdin.
use gleam_core::config::PackageConfig;
use gleam_core::manifest::Manifest;
use std::io::{BufRead, Write};

fn unhex(s: &str) -> String {
    let bytes: Vec<u8> = (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect();
    String::from_utf8(bytes).expect("utf-8 document")
}

fn answer(mode: &str, s: &str) -> String {
    let out = if mode == "manifest" {
        match toml::from_str::<Manifest>(s) { Ok(m) => format!("OK {}", serde_json::to_string(&m).unwrap()), Err(e) => format!("ERR {}", e) }
    } else {
        match toml::from_str::<PackageConfig>(s) { Ok(c) => format!("OK {}", serde_json::to_string(&c).unwrap()), Err(e) => format!("ERR {}", e) }
    };
    out.replace('\\', "\\\\").replace('\n', "\\n").replace('\r', "\\r")
}

fn main() {
    let mode = std::env::args().nth(1).unwrap_or_default();
    let stdin = std::io::stdin();
    let mut out = std::io::BufWriter::new(std::io::stdout());
    for line in stdin.lock().lines() {
        let line = line.unwrap();
        writeln!(out, "{}", answer(&mode, &unhex(line.trim()))).unwrap();
    }
}
