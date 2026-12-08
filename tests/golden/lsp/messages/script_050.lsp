Content-Type: application/vscode-jsonrpc; charset=utf-8
CONTENT-LENGTH: 51

{"id":"id-7","jsonrpc":"2.0","result":{"a":[true]}}Content-Length: 234

{"params":{"textDocument":{"uri":"file://server/C:/share/app.gleam","version":79},"contentChanges":[{"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}]},"method":"textDocument/didChange","jsonrpc":"2.0"}content-length: 184
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///home/user/project/src/..","version":77},"contentChanges":[{"text":"fn wobble() { todo }"}]},"jsonrpc":"2.0"}CONTENT-LENGTH: 241

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/caf%C3%A9/src/menu.gleam","languageId":"gleam","version":7,"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}},"method":"textDocument/didOpen"}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 96

{"method":"textDocument/codeLens","params":{"anything":[1,2,3]},"jsonrpc":"2.0","id":1146766345}Content-Length: 41
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"new"}content-length: 73

{"method":"workspace/didChangeConfiguration","params":{},"jsonrpc":"2.0"}content-length: 142

{"params":{"changes":[{"uri":"file:///home/user/project/src/app.gleam","type":1}]},"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles"}Content-Length: 162

{"params":{"textDocument":{"uri":"file:///C:/Users/me/project/src/app.gleam"},"text":"pub fn main() {\n  1\n}\n"},"method":"textDocument/didSave","jsonrpc":"2.0"}Content-Length: 234

{"method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///home/user/caf\u00e9/src/menu.gleam","version":66},"contentChanges":[{"range":{"start":{"line":-1,"character":0},"end":{"line":8,"character":53}},"text":""}]}}Content-Length: 48

{"jsonrpc":"2.0","id":"a b","method":"shutdown"}content-length: 36

{"method": "exit", "jsonrpc": "2.0"}