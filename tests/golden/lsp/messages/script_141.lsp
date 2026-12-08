Content-Length: 24

{"method":"initialized"}Content-Length: 64

{"jsonrpc": "2.0", "method": "$/port/progress", "params": "new"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 231

{"params":{"textDocument":{"uri":"file:///home/user/project/src/..","languageId":"gleam","version":7,"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}},"jsonrpc":"2.0","method":"textDocument/didOpen"}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 134

{"params":{"textDocument":{"uri":"file:///home/user/project/src/%2e%2E/gleam.toml"}},"jsonrpc":"2.0","method":"textDocument/didClose"}Content-Length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"end"}Content-Length: 63

{"jsonrpc":"2.0","method":"$/port/progress","params":"compile"}CONTENT-LENGTH: 129

{"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":"file:///home/user/project/src/\nsplit.gleam"}}}content-length: 197

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:/home/user/project/src/app.gleam","version":10},"contentChanges":[{"text":"control \u0001\u001f end\r\n"}]}}content-length: 44

{"jsonrpc":"2.0","method":"$/cancelRequest"}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 343

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/./app.gleam","version":74},"contentChanges":[{"text":"pub const name = \"café ☕\"\n"},{"range":{"start":{"line":22,"character":78},"end":{"line":19,"character":14}},"text":"pub const name = \"café ☕\"\n","rangeLength":4}]}}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 76

{
  "jsonrpc": "2.0",
  "method": "$/port/progress",
  "params": "compile"
}content-length: 124

{"method":"textDocument/didClose","params":{"textDocument":{"uri":"file:/home/user/project/src/app.gleam"}},"jsonrpc":"2.0"}CONTENT-LENGTH: 59
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"$/port/progress","params":"end"}Content-Length: 44

{"jsonrpc": "2.0", "method": "$/port/pause"}content-length: 50

{
  "jsonrpc": "2.0",
  "method": "$/port/pause"
}Content-Length: 63

{"jsonrpc":"2.0","method":"$/port/progress","params":"compile"}Content-Length: 66

{"jsonrpc": "2.0", "method": "$/port/progress", "params": "begin"}Content-Length: 192

{"params":{"textDocument":{"uri":"  file:///home/user/project/src/app.gleam\t"},"options":{"tabSize":2,"insertSpaces":true}},"method":"textDocument/formatting","jsonrpc":"2.0","id":1161851502}content-length: 124

{"params":{"textDocument":{"uri":"file:/home/user/project/src/app.gleam"}},"jsonrpc":"2.0","method":"textDocument/didClose"}Content-Length: 164

{"method":"textDocument/prepareRename","params":{"textDocument":{"uri":"file:///home/user/project/gleam.toml"},"position":{"line":20,"character":34}},"id":88457430}Content-Length: 44

{"jsonrpc": "2.0", "method": "$/port/pause"}content-length: 76

{"params":{"anything":[1,2,3]},"id":"id-7","method":"textDocument/codeLens"}Content-Length: 189

{"jsonrpc":"2.0","id":1808419360,"method":"textDocument/documentHighlight","params":{"textDocument":{"uri":"file:///home/user/project/src/%zz.gleam"},"position":{"line":16,"character":50}}}CONTENT-LENGTH: 72

{
  "jsonrpc": "2.0",
  "method": "$/port/progress",
  "params": "end"
}Content-Length: 335

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/%FF.gleam","version":27},"contentChanges":[{"range":{"start":{"line":23,"character":69},"end":{"line":24,"character":25}},"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n","rangeLength":3}]},"method":"textDocument/didChange"}CONTENT-LENGTH: 80

{
  "id": 1159610834,
  "error": {
    "code": -32601,
    "message": "no"
  }
}content-length: 37

{"method":"shutdown","id":1803677041}Content-Length: 33

{"method":"exit","jsonrpc":"2.0"}