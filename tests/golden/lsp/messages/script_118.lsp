CONTENT-LENGTH: 41
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 116
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"textDocument/didClose","params":{"textDocument":{"uri":"file:///home/user/project/test/app_test.gleam"}}}content-length: 145

{"jsonrpc":"2.0","params":{"changes":[{"uri":"file:///home/user/caf\u00e9/src/menu.gleam","type":3}]},"method":"workspace/didChangeWatchedFiles"}CONTENT-LENGTH: 144
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"params":{"textDocument":{"uri":"FILE:///home/user/project/src/app.gleam","version":91},"contentChanges":[]},"method":"textDocument/didChange"}content-length: 159

{
  "jsonrpc": "2.0",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/café/src/menu.gleam"
    }
  },
  "method": "textDocument/didSave"
}content-length: 137

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/a%2Fb.gleam"},"text":""},"method":"textDocument/didSave"}Content-Length: 45

{"method":"workspace/didChangeConfiguration"}Content-Type: application/vscode-jsonrpc; charset=utf-8
Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 236

{
  "method": "textDocument/didOpen",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/\nsplit.gleam",
      "languageId": "gleam",
      "version": 2,
      "text": "pub fn main() {\n  1\n}\n"
    }
  }
}Content-Type: application/vscode-jsonrpc; charset=utf-8
content-length: 84

{"jsonrpc":"2.0","params":{"changes":[]},"method":"workspace/didChangeWatchedFiles"}CONTENT-LENGTH: 97

{"params":{"anything":[1,2,3]},"id":1890035661,"jsonrpc":"2.0","method":"textDocument/inlayHint"}CONTENT-LENGTH: 202

{"method":"textDocument/didOpen","jsonrpc":"2.0","params":{"textDocument":{"uri":"file://LOCALHOST/home/user/project/src/app.gleam","languageId":"gleam","version":3,"text":"pub fn main() {\n  1\n}\n"}}}Content-Length: 130

{"method": "textDocument/didClose", "jsonrpc": "2.0", "params": {"textDocument": {"uri": "file:///home/user/project/gleam.toml"}}}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 199

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/","version":84},"contentChanges":[{"text":"// tab\there, quote \" and backslash \\\n"}]}}Content-Length: 214

{"params":{"textDocument":{"uri":"file:///home/user/project/src/odd name {1}.gleam"},"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"},"method":"textDocument/didSave","jsonrpc":"2.0"}Content-Length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"new"}Content-Length: 238

{
  "jsonrpc": "2.0",
  "params": {
    "textDocument": {
      "uri": "file:/home/user/project/src/app.gleam"
    },
    "position": {
      "line": 3,
      "character": 6
    }
  },
  "method": "textDocument/completion",
  "id": "92"
}