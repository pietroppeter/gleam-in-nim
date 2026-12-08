Content-Length: 238

{
  "method": "textDocument/formatting",
  "id": "a b",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/odd name {1}.gleam"
    },
    "options": {
      "tabSize": 2,
      "insertSpaces": true
    }
  }
}Content-Length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"new"}Content-Length: 400
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:/home/user/project/src/app.gleam","version":8},"contentChanges":[{"range":{"start":{"line":26,"character":9},"end":{"line":19,"character":5}},"text":"fn wobble() { todo }"},{"range":{"start":{"line":34,"character":53},"end":{"line":12,"character":63}},"text":"emoji 😀 and è"},{"text":"emoji 😀 and è"}]}}CONTENT-LENGTH: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 238
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"FILE:///home/user/project/src/app.gleam","languageId":"gleam","version":1,"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}}}content-length: 54

{"jsonrpc":"2.0","id":967957258,"result":{"a":[true]}}content-length: 185
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"textDocument/didOpen","jsonrpc":"2.0","params":{"textDocument":{"uri":"FILE:///home/user/project/src/app.gleam","languageId":"gleam","version":7,"text":"emoji 😀 and è"}}}CONTENT-LENGTH: 283
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"workspace/didChangeWatchedFiles","params":{"changes":[{"uri":"file:///home/user/project/src/nested/../app.gleam","type":2},{"uri":"file:///home/user/project/src/app.gleam#fragment","type":3},{"uri":"  file:///home/user/project/src/app.gleam\t","type":2}]},"jsonrpc":"2.0"}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 157

{"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam#fragment"}},"id":1454610040,"jsonrpc":"2.0"}CONTENT-LENGTH: 50

{
  "jsonrpc": "2.0",
  "method": "$/port/pause"
}CONTENT-LENGTH: 55

{"id":159024678,"error":{"code":-32601,"message":"no"}}CONTENT-LENGTH: 200

{"id":386106681,"jsonrpc":"2.0","method":"textDocument/rename","params":{"textDocument":{"uri":"file:///home/user/project/src/\nsplit.gleam"},"position":{"line":38,"character":15},"newName":"wibble"}}content-length: 65

{"method":"$/cancelRequest","params":{"value":1},"jsonrpc":"2.0"}Content-Length: 151

{"method":"workspace/didChangeWatchedFiles","params":{"changes":[{"uri":"file://LOCALHOST/home/user/project/src/app.gleam","type":2}]},"jsonrpc":"2.0"}CONTENT-LENGTH: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 97

{"jsonrpc":"2.0","method":"textDocument/inlayHint","id":1346626035,"params":{"anything":[1,2,3]}}Content-Type: application/vscode-jsonrpc; charset=utf-8
Content-Length: 225

{"params":{"textDocument":{"uri":"file:///home/user/my%20project/src/app.gleam"},"position":{"line":32,"character":68},"context":{"includeDeclaration":false}},"method":"textDocument/references","id":951204796,"jsonrpc":"2.0"}Content-Length: 223

{"jsonrpc":"2.0","method":"textDocument/references","id":1882015055,"params":{"textDocument":{"uri":"file:///home/user/project/src/\nsplit.gleam"},"position":{"line":2,"character":21},"context":{"includeDeclaration":true}}}content-length: 123

{
  "id": "a b",
  "params": {
    "anything": [
      1,
      2,
      3
    ]
  },
  "method": "textDocument/codeLens"
}content-length: 50

{
  "jsonrpc": "2.0",
  "method": "$/port/pause"
}Content-Length: 207

{"jsonrpc": "2.0", "params": {"files": [{"oldUri": "file:///home/user/project/src/odd name {1}.gleam", "newUri": "file://server/C:/share/app.gleam"}]}, "method": "workspace/willRenameFiles", "id": 908920896}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 47

{"id": "abc", "result": null, "jsonrpc": "2.0"}Content-Length: 181

{"jsonrpc":"2.0","id":1919139665,"method":"textDocument/signatureHelp","params":{"textDocument":{"uri":"file:///c%7C/Users/me/src/app.gleam"},"position":{"line":25,"character":56}}}CONTENT-LENGTH: 216

{"method":"textDocument/didOpen","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/app/router.gleam","languageId":"gleam","version":2,"text":"// tab\there, quote \" and backslash \\\n"}}}content-length: 136

{"params": {"textDocument": {"uri": "file:///home/user/project/src/\nsplit.gleam"}}, "method": "textDocument/didSave", "jsonrpc": "2.0"}CONTENT-LENGTH: 86

{"jsonrpc":"2.0","params":{"anything":[1,2,3]},"id":"abc","method":"workspace/symbol"}