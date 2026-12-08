Content-Length: 91

{"method":"textDocument/codeLens","id":"abc","jsonrpc":"2.0","params":{"anything":[1,2,3]}}CONTENT-LENGTH: 218

{
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/nested/../app.gleam",
      "version": 0
    },
    "contentChanges": []
  },
  "jsonrpc": "2.0",
  "method": "textDocument/didChange"
}Content-Length: 115

{"method": "textDocument/didClose", "params": {"textDocument": {"uri": "FILE:///home/user/project/src/app.gleam"}}}Content-Length: 193

{"method":"textDocument/typeDefinition","jsonrpc":"2.0","id":486970368,"params":{"textDocument":{"uri":"file://localhost/home/user/project/src/app.gleam"},"position":{"line":5,"character":51}}}Content-Length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"new"}content-length: 208

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/%2e%2E/gleam.toml","languageId":"gleam","version":6,"text":"pub const name = \"café ☕\"\n"}},"method":"textDocument/didOpen"}CONTENT-LENGTH: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 265

{"jsonrpc":"2.0","params":{"changes":[{"uri":"file:///home/user/caf%C3%A9/src/menu.gleam","type":1},{"uri":"file:///home/user/project/src/\nsplit.gleam","type":2},{"uri":"file:/home/user/project/src/app.gleam","type":3}]},"method":"workspace/didChangeWatchedFiles"}Content-Length: 56

{
  "result": 1,
  "jsonrpc": "2.0",
  "id": 541529896
}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 100

{
  "error": {
    "code": -32601,
    "message": "no"
  },
  "jsonrpc": "2.0",
  "id": 1779398380
}content-length: 41

{"result":null,"id":"92","jsonrpc":"2.0"}Content-Length: 214

{"jsonrpc":"2.0","id":1750462672,"method":"textDocument/references","params":{"textDocument":{"uri":"file://server/C:/share/app.gleam"},"position":{"line":16,"character":37},"context":{"includeDeclaration":false}}}