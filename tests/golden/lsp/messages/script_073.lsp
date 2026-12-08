content-length: 168
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"textDocument/completion","params":{"textDocument":{"uri":"file:///C:/Users/me/project/src/app.gleam"},"position":{"line":38,"character":80}},"id":1553358302}content-length: 146

{"method": "textDocument/didChange", "params": {"textDocument": {"uri": "file://server/C:/share/app.gleam", "version": 79}, "contentChanges": []}}CONTENT-LENGTH: 194

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:/home/user/project/src/app.gleam","version":66},"contentChanges":[{"text":"pub fn main() {\n  1\n}\n"}]},"method":"textDocument/didChange"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 64

{"jsonrpc": "2.0", "method": "$/port/progress", "params": "new"}Content-Length: 141

{"method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///home/user/project/gleam.toml","version":45},"contentChanges":[]}}Content-Length: 61

{"jsonrpc":"2.0","method":"$/port/progress","params":"begin"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 186

{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///home/user/project/src/..","languageId":"gleam","version":8,"text":"pub fn main() {\n  1\n}\n"}}}Content-Length: 74

{
  "jsonrpc": "2.0",
  "method": "$/port/progress",
  "params": "begin"
}Content-Length: 201

{"params":{"textDocument":{"uri":"file:///home/user/project/src/nested/../app.gleam","version":47},"contentChanges":[{"text":"fn wobble() { todo }"}]},"jsonrpc":"2.0","method":"textDocument/didChange"}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 97

{"method":"textDocument/inlayHint","jsonrpc":"2.0","id":1051165450,"params":{"anything":[1,2,3]}}Content-Length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"end"}Content-Length: 307

{
  "method": "textDocument/didOpen",
  "jsonrpc": "2.0",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/nested/../app.gleam",
      "languageId": "gleam",
      "version": 5,
      "text": "import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"
    }
  }
}Content-Length: 291

{"jsonrpc": "2.0", "params": {"changes": [{"uri": "file:///home/user/project/src/%2e%2E/gleam.toml", "type": 3}, {"uri": "file:///home/user/project/src/%zz.gleam", "type": 2}, {"uri": "file:///home/user/project/test/app_test.gleam", "type": 1}]}, "method": "workspace/didChangeWatchedFiles"}