// Reads Markdown documents from stdin, separated by NUL bytes, and writes each
// rendered the way Gleam renders documentation (compiler-core/src/docs.rs,
// `render_markdown`): `Options::all()`, then `push_html`. Outputs are
// separated by NUL bytes too.
use std::io::{Read, Write};

fn main() {
    std::panic::set_hook(Box::new(|_| {}));
    let mut input = Vec::new();
    std::io::stdin().read_to_end(&mut input).unwrap();
    let mut out = std::io::stdout().lock();
    for (i, doc) in input.split(|b| *b == 0).enumerate() {
        if i > 0 {
            out.write_all(&[0]).unwrap();
        }
        let text = std::str::from_utf8(doc).unwrap();
        let rendered = std::panic::catch_unwind(|| {
            let mut s = String::with_capacity(text.len() * 3 / 2);
            let p = pulldown_cmark::Parser::new_ext(text, pulldown_cmark::Options::all());
            pulldown_cmark::html::push_html(&mut s, p);
            s
        });
        match rendered {
            Ok(s) => out.write_all(s.as_bytes()).unwrap(),
            // The crate panics on some inputs; so does the port, on the same ones.
            Err(_) => out.write_all(b"\x01PANIC").unwrap(),
        }
    }
}
