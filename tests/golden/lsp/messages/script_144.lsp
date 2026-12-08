Content-Length: 225

{"params":{"textDocument":{"uri":"file://server/share/app.gleam","version":9},"contentChanges":[{"text":"control \u0001\u001f end\r\n"},{"text":"pub fn main() {\n  1\n}\n"}]},"jsonrpc":"2.0","method":"textDocument/didChange"}Content-Length: 192

{"params":{"textDocument":{"uri":"file:///c%7C/Users/me/src/app.gleam"},"position":{"line":20,"character":72},"newName":"wibble"},"id":783209718,"jsonrpc":"2.0","method":"textDocument/rename"}Content-Length: 298

{"params":{"textDocument":{"uri":"file:///home/user/project/test/app_test.gleam","version":80},"contentChanges":[{"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"},{"text":"pub const name = \"caf\u00e9 \u2615\"\n"}]},"jsonrpc":"2.0","method":"textDocument/didChange"}Content-Length: 241

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/%FF.gleam","version":48},"contentChanges":[{"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}]}}Content-Length: 72

{
  "jsonrpc": "2.0",
  "method": "$/port/progress",
  "params": "new"
}