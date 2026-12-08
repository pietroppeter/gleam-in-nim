// SPDX-License-Identifier: Apache-2.0
//
// Not upstream code: a test that capture_messages.sh adds to the language
// server of the oracle copy (as src/port_trace.rs) to record what upstream's
// `MessageBuffer` (messages.rs) and `ConnectionProgressReporter`
// (progress.rs) do with a stream of LSP messages. tests/test_messages.nim
// replays the same streams through the port and compares the traces.
//
// A script is the bytes an editor writes: framed JSON-RPC messages. Two
// notification methods are the script's own and are not sent:
// `$/port/pause` ends a burst of messages (the editor pauses), and
// `$/port/progress` with params "new", "begin", "end" or "compile" calls the
// progress reporter.

use crate::messages::{Message, MessageBuffer, Next, Notification, Request};
use crate::progress::{ConnectionProgressReporter, ProgressReporter};
use std::io::BufReader;
use std::panic::{AssertUnwindSafe, catch_unwind};

fn request_name(r: &Request) -> &'static str {
    match r {
        Request::Format(_) => "Format",
        Request::Hover(_) => "Hover",
        Request::GoToDefinition(_) => "GoToDefinition",
        Request::GoToTypeDefinition(_) => "GoToTypeDefinition",
        Request::Completion(_) => "Completion",
        Request::CodeAction(_) => "CodeAction",
        Request::SignatureHelp(_) => "SignatureHelp",
        Request::DocumentSymbol(_) => "DocumentSymbol",
        Request::FoldingRange(_) => "FoldingRange",
        Request::PrepareRename(_) => "PrepareRename",
        Request::Rename(_) => "Rename",
        Request::FindReferences(_) => "FindReferences",
        Request::DocumentHighlight(_) => "DocumentHighlight",
        Request::RenameFiles(_) => "RenameFiles",
    }
}

fn message_line(m: &Message) -> String {
    let json = |s: &str| serde_json::to_string(s).unwrap();
    match m {
        Message::Request(id, r) => format!("  request {id} {}", request_name(r)),
        Message::Notification(n) => match n {
            Notification::SourceFileChangedInMemory { path, text } => {
                format!("  changed {} {}", json(path.as_str()), json(text))
            }
            Notification::SourceFileOpened { path, text } => {
                format!("  opened {} {}", json(path.as_str()), json(text))
            }
            Notification::SourceFileClosed { path } => format!("  closed {}", json(path.as_str())),
            Notification::SourceFileSaved { path } => format!("  saved {}", json(path.as_str())),
            Notification::ConfigFileChanged { path } => {
                format!("  config changed {}", json(path.as_str()))
            }
            Notification::CompilePlease => "  compile please".into(),
        },
    }
}

fn drain(client: &lsp_server::Connection, out: &mut String) {
    while let Ok(message) = client.receiver.try_recv() {
        let mut bytes = Vec::new();
        message.write(&mut bytes).unwrap();
        out.push_str(&format!("sent {}\n", serde_json::to_string(&String::from_utf8(bytes).unwrap()).unwrap()));
    }
}

pub fn trace(bytes: &[u8]) -> String {
    let mut out = String::new();
    let mut reader = BufReader::new(bytes);
    let mut bursts: Vec<Vec<lsp_server::Message>> = vec![vec![]];
    loop {
        match lsp_server::Message::read(&mut reader) {
            Ok(Some(lsp_server::Message::Notification(n))) if n.method == "$/port/pause" => {
                bursts.push(vec![])
            }
            Ok(Some(m)) => bursts.last_mut().unwrap().push(m),
            Ok(None) => break,
            Err(_) => {
                out.push_str("read error\n");
                break;
            }
        }
    }
    let (server, client) = lsp_server::Connection::memory();
    let mut buffer = MessageBuffer::new();
    let initialise_params = lsp_types::InitializeParams::default();
    let mut reporter: Option<ConnectionProgressReporter<'_>> = None;
    'bursts: for burst in bursts {
        for m in burst {
            match m {
                lsp_server::Message::Notification(n) if n.method == "$/port/progress" => {
                    match n.params.as_str().unwrap() {
                        "new" => {
                            reporter =
                                Some(ConnectionProgressReporter::new(&server, &initialise_params))
                        }
                        "begin" => reporter.as_ref().unwrap().dependency_downloading_started(),
                        "end" => reporter.as_ref().unwrap().dependency_downloading_finished(),
                        _ => {
                            let r = reporter.as_ref().unwrap();
                            r.compilation_started();
                            r.compilation_finished();
                        }
                    }
                }
                m => client.sender.send(m).unwrap(),
            }
        }
        loop {
            if server.receiver.is_empty() && buffer.is_empty_for_port_trace() {
                break;
            }
            match catch_unwind(AssertUnwindSafe(|| buffer.receive(&server))) {
                Ok(Ok(Next::MorePlease)) => out.push_str("more\n"),
                Ok(Ok(Next::Stop)) => {
                    out.push_str("stop\n");
                    break 'bursts;
                }
                Ok(Ok(Next::Handle(messages))) => {
                    out.push_str("handle\n");
                    for m in &messages {
                        out.push_str(&message_line(m));
                        out.push('\n');
                    }
                }
                Ok(Err(_)) => {
                    out.push_str("error\n");
                    break 'bursts;
                }
                Err(_) => {
                    out.push_str("panic\n");
                    break 'bursts;
                }
            }
        }
        drain(&client, &mut out);
    }
    drain(&client, &mut out);
    out
}

#[test]
fn port_trace() {
    let Ok(dir) = std::env::var("MESSAGE_SCRIPTS") else {
        return;
    };
    std::panic::set_hook(Box::new(|_| {}));
    let mut paths: Vec<_> = std::fs::read_dir(&dir)
        .unwrap()
        .map(|e| e.unwrap().path())
        .filter(|p| p.extension().is_some_and(|e| e == "lsp"))
        .collect();
    paths.sort();
    for path in paths {
        let bytes = std::fs::read(&path).unwrap();
        std::fs::write(path.with_extension("trace"), trace(&bytes)).unwrap();
    }
}

/// What `path` (lib.rs) makes of each URL of a file of JSON strings, one per
/// line: the path, or `panic` where it (or `Url::parse`) panics or fails.
#[test]
fn port_trace_urls() {
    let Ok(file) = std::env::var("MESSAGE_URLS") else {
        return;
    };
    std::panic::set_hook(Box::new(|_| {}));
    let mut out = String::new();
    for line in std::fs::read_to_string(&file).unwrap().lines() {
        let url: String = serde_json::from_str(line).unwrap();
        let result = catch_unwind(|| {
            let uri: lsp_types::Uri = serde_json::from_value(serde_json::Value::String(url)).unwrap();
            crate::path(&uri)
        });
        match result {
            Ok(path) => out.push_str(&serde_json::to_string(path.as_str()).unwrap()),
            Err(_) => out.push_str("panic"),
        }
        out.push('\n');
    }
    std::fs::write(std::path::Path::new(&file).with_extension("trace"), out).unwrap();
}
