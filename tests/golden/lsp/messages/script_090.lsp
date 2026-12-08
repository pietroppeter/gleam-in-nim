Content-Type: application/vscode-jsonrpc; charset=utf-8
CONTENT-LENGTH: 64

{"jsonrpc": "2.0", "method": "$/port/progress", "params": "new"}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 289
Content-Type: application/vscode-jsonrpc; charset=utf-8

{
  "method": "textDocument/didChange",
  "jsonrpc": "2.0",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/%2e%2E/gleam.toml",
      "version": 86
    },
    "contentChanges": [
      {
        "text": "pub const name = \"café ☕\"\n"
      }
    ]
  }
}Content-Length: 179

{"method":"textDocument/formatting","params":{"textDocument":{"uri":"file://LOCALHOST/home/user/project/src/app.gleam"},"options":{"tabSize":2,"insertSpaces":true}},"id":29998457}content-length: 200

{"jsonrpc": "2.0", "method": "textDocument/completion", "params": {"textDocument": {"uri": "file:///home/user/project/src/app.gleam#fragment"}, "position": {"line": 39, "character": 65}}, "id": "a b"}CONTENT-LENGTH: 71
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"error":{"code":-32601,"message":"no"},"jsonrpc":"2.0","id":867917095}Content-Length: 500
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"textDocument/didChange","params":{"textDocument":{"uri":"file://server/C:/share/app.gleam","version":2},"contentChanges":[{"text":"control \u0001\u001f end\r\n"},{"range":{"start":{"line":16,"character":52},"end":{"line":26,"character":13}},"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n","rangeLength":5},{"range":{"start":{"line":5,"character":15},"end":{"line":24,"character":14}},"text":"control \u0001\u001f end\r\n","rangeLength":3}]},"jsonrpc":"2.0"}CONTENT-LENGTH: 324

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/test/app_test.gleam","version":3},"contentChanges":[{"range":{"start":{"line":36,"character":45},"end":{"line":32,"character":80}},"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}]}}CONTENT-LENGTH: 50

{
  "jsonrpc": "2.0",
  "method": "$/port/pause"
}Content-Length: 215

{"method":"textDocument/didOpen","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/%2e%2E/gleam.toml","languageId":"gleam","version":6,"text":"pub const name = \"caf\u00e9 \u2615\"\n"}}}content-length: 204

{"method":"textDocument/rename","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:\\\\\\home\\user\\project\\src\\app.gleam"},"position":{"line":17,"character":67},"newName":"wibble"},"id":1624886698}Content-Length: 84

{"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles","params":{"changes":[]}}CONTENT-LENGTH: 192
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///c%7C/Users/me/src/app.gleam","version":58},"contentChanges":[{"text":"pub fn main() {\n  1\n}\n"}]},"jsonrpc":"2.0"}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 202
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///home/user/project/src/odd name {1}.gleam","languageId":"gleam","version":5,"text":"pub fn main() {\n  1\n}\n"}},"jsonrpc":"2.0"}Content-Length: 226
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","id":194905536,"params":{"textDocument":{"uri":"file:///home/user/project/src/app/router.gleam"},"position":{"line":33,"character":72},"context":{"includeDeclaration":true}},"method":"textDocument/references"}CONTENT-LENGTH: 248
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","id":"a b","method":"textDocument/codeAction","params":{"textDocument":{"uri":"file:///home/user/caf%C3%A9/src/menu.gleam"},"range":{"start":{"line":7,"character":28},"end":{"line":22,"character":61}},"context":{"diagnostics":[]}}}Content-Length: 245

{
  "params": {
    "textDocument": {
      "uri": "FILE:///home/user/project/src/app.gleam"
    },
    "position": {
      "line": 28,
      "character": 3
    }
  },
  "id": "abc",
  "jsonrpc": "2.0",
  "method": "textDocument/signatureHelp"
}CONTENT-LENGTH: 72

{"id":1676638917,"error":{"code":-32601,"message":"no"},"jsonrpc":"2.0"}CONTENT-LENGTH: 173

{"method":"textDocument/typeDefinition","params":{"textDocument":{"uri":"file:///home/user/project/"},"position":{"line":34,"character":31}},"jsonrpc":"2.0","id":1782857956}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 72

{
  "jsonrpc": "2.0",
  "method": "$/port/progress",
  "params": "end"
}Content-Length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"end"}CONTENT-LENGTH: 205

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file://server/C:/share/app.gleam","version":54},"contentChanges":[{"text":"// tab\there, quote \" and backslash \\\n"}]}}content-length: 50

{
  "jsonrpc": "2.0",
  "method": "$/port/pause"
}Content-Length: 64

{"jsonrpc": "2.0", "method": "$/port/progress", "params": "end"}CONTENT-LENGTH: 44

{"jsonrpc": "2.0", "method": "$/port/pause"}content-length: 227

{"jsonrpc": "2.0", "params": {"changes": [{"uri": "file:///home/user/project/src/\nsplit.gleam", "type": 1}, {"uri": "file://localhost/home/user/project/src/app.gleam", "type": 1}]}, "method": "workspace/didChangeWatchedFiles"}Content-Length: 72

{"error":{"code":-32601,"message":"no"},"id":1629602261,"jsonrpc":"2.0"}Content-Length: 135

{"jsonrpc":"2.0","params":{"changes":[{"uri":"file://server/C:/share/app.gleam","type":3}]},"method":"workspace/didChangeWatchedFiles"}content-length: 130

{"params":{"textDocument":{"uri":"file:///home/user/my%20project/src/app.gleam"}},"jsonrpc":"2.0","method":"textDocument/didSave"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 270

{"params":{"changes":[{"uri":"file:///C:/Users/me/project/src/app.gleam","type":2},{"uri":"file:///home/user/caf%C3%A9/src/menu.gleam","type":3},{"uri":"file:///home/user/my%20project/src/app.gleam","type":3}]},"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles"}content-length: 186

{"params":{"textDocument":{"uri":"file:///home/user/project/src/\nsplit.gleam"},"position":{"line":17,"character":51}},"jsonrpc":"2.0","method":"textDocument/completion","id":1401261062}Content-Length: 185
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"id":"id-7","method":"textDocument/typeDefinition","params":{"textDocument":{"uri":"file:///home/user/caf%C3%A9/src/menu.gleam"},"position":{"line":33,"character":34}},"jsonrpc":"2.0"}