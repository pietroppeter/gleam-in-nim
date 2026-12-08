CONTENT-LENGTH: 150

{"method":"workspace/didChangeWatchedFiles","params":{"changes":[{"uri":"file:///home/user/project/src/app.gleam?query=1","type":3}]},"jsonrpc":"2.0"}CONTENT-LENGTH: 124

{
  "params": {
    "anything": [
      1,
      2,
      3
    ]
  },
  "method": "textDocument/inlayHint",
  "id": "abc"
}Content-Length: 251

{
  "id": "92",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/my%20project/src/app.gleam"
    },
    "position": {
      "line": 36,
      "character": 77
    }
  },
  "jsonrpc": "2.0",
  "method": "textDocument/typeDefinition"
}CONTENT-LENGTH: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"new"}content-length: 247
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///home/user/project/test/app_test.gleam","version":37},"contentChanges":[{"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}]}}Content-Length: 63

{"method":"shutdown","id":"id-7","jsonrpc":"2.0","params":null}content-length: 162

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/a%2Fb.gleam","version":45},"contentChanges":[]},"method":"textDocument/didChange"}