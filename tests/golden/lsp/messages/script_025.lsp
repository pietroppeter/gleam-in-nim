content-length: 44

{"jsonrpc": "2.0", "method": "$/port/pause"}Content-Type: application/vscode-jsonrpc; charset=utf-8
content-length: 195

{"params":{"textDocument":{"uri":"file:///home/user/project/src/./app.gleam","languageId":"gleam","version":3,"text":"pub fn main() {\n  1\n}\n"}},"jsonrpc":"2.0","method":"textDocument/didOpen"}Content-Length: 163

{"id":18917260,"params":{"textDocument":{"uri":"file:///home/user/project/src/.."},"options":{"tabSize":2,"insertSpaces":true}},"method":"textDocument/formatting"}Content-Length: 140

{"id":63910873,"params":{"textDocument":{"uri":"file:///home/user/project/src/nested/../app.gleam"}},"method":"textDocument/documentSymbol"}CONTENT-LENGTH: 138

{
  "id": "abc",
  "jsonrpc": "2.0",
  "method": "workspace/symbol",
  "params": {
    "anything": [
      1,
      2,
      3
    ]
  }
}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 206
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///home/user/project/src/app/router.gleam","version":32},"contentChanges":[{"text":"control \u0001\u001f end\r\n"}]}}Content-Length: 92

{"id":"a b","jsonrpc":"2.0","params":{"anything":[1,2,3]},"method":"textDocument/inlayHint"}content-length: 201

{"method":"textDocument/didOpen","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/\nsplit.gleam","languageId":"gleam","version":9,"text":"emoji \ud83d\ude00 and \u00e8"}}}Content-Length: 40

{"jsonrpc":"2.0","id":"id-7","result":1}content-length: 132
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"textDocument/didClose","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/test/app_test.gleam"}}}Content-Length: 177

{"method":"textDocument/didOpen","params":{"textDocument":{"uri":"file://localhost/home/user/project/src/app.gleam","languageId":"gleam","version":4,"text":""}},"jsonrpc":"2.0"}Content-Length: 41
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 71

{"jsonrpc":"2.0","error":{"code":-32601,"message":"no"},"id":917397798}Content-Length: 269

{"method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///home/user/project/src/\nsplit.gleam","version":19},"contentChanges":[{"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"},{"text":"control \u0001\u001f end\r\n"}]}}CONTENT-LENGTH: 183

{"method":"textDocument/formatting","id":"a b","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam"},"options":{"tabSize":2,"insertSpaces":true}}}CONTENT-LENGTH: 286

{
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/%2e%2E/gleam.toml",
      "version": 58
    },
    "contentChanges": [
      {
        "text": "emoji \ud83d\ude00 and \u00e8"
      }
    ]
  },
  "jsonrpc": "2.0",
  "method": "textDocument/didChange"
}Content-Length: 122

{"method":"textDocument/didSave","params":{"textDocument":{"uri":"file:///home/user/project/gleam.toml"}},"jsonrpc":"2.0"}Content-Type: application/vscode-jsonrpc; charset=utf-8
content-length: 216

{"params":{"textDocument":{"uri":"file:\\\\\\home\\user\\project\\src\\app.gleam","languageId":"gleam","version":1,"text":"// tab\there, quote \" and backslash \\\n"}},"jsonrpc":"2.0","method":"textDocument/didOpen"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 241

{
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/app.gleam#fragment",
      "languageId": "gleam",
      "version": 6,
      "text": "pub fn main() {\n  1\n}\n"
    }
  },
  "method": "textDocument/didOpen"
}Content-Length: 300

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/nested/../app.gleam","version":37},"contentChanges":[{"range":{"start":{"line":26,"character":27},"end":{"line":18,"character":58}},"text":"// tab\there, quote \" and backslash \\\n"}]},"method":"textDocument/didChange"}CONTENT-LENGTH: 311

{"jsonrpc": "2.0", "params": {"textDocument": {"uri": "file:///home/user/project/src/a%2Fb.gleam", "version": 17}, "contentChanges": [{"text": ""}, {"text": "import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}, {"text": "control \u0001\u001f end\r\n"}]}, "method": "textDocument/didChange"}