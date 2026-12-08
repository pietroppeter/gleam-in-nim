Content-Length: 97

{"params":{"textDocument":{"uri":"file:///home/user/project/"}},"method":"textDocument/didClose"}content-length: 102
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"params": {"anything": [1, 2, 3]}, "jsonrpc": "2.0", "method": "textDocument/inlayHint", "id": "abc"}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 246

{"method":"textDocument/didOpen","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam?query=1","languageId":"gleam","version":3,"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}}}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 293

{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///home/user/project/test/app_test.gleam","version":97},"contentChanges":[{"range":{"start":{"line":31,"character":51},"end":{"line":34,"character":0}},"text":"pub const name = \"caf\u00e9 \u2615\"\n"}]}}content-length: 84

{"params":{"changes":[]},"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles"}Content-Type: application/vscode-jsonrpc; charset=utf-8
content-length: 50

{
  "jsonrpc": "2.0",
  "method": "$/port/pause"
}