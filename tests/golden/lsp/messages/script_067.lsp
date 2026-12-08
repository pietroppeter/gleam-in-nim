Content-Type: application/vscode-jsonrpc; charset=utf-8
content-length: 196

{"params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam"},"position":{"line":10,"character":63},"newName":"wibble"},"id":164776238,"method":"textDocument/rename","jsonrpc":"2.0"}CONTENT-LENGTH: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Type: application/vscode-jsonrpc; charset=utf-8
Content-Length: 54

{"jsonrpc":"2.0","result":{"a":[true]},"id":951561188}content-length: 250

{
  "jsonrpc": "2.0",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/caf%C3%A9/src/menu.gleam",
      "languageId": "gleam",
      "version": 2,
      "text": "fn wobble() { todo }"
    }
  },
  "method": "textDocument/didOpen"
}CONTENT-LENGTH: 226
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"id":1798515,"params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam?query=1"},"position":{"line":26,"character":59},"context":{"includeDeclaration":false}},"jsonrpc":"2.0","method":"textDocument/references"}content-length: 189

{"method":"textDocument/typeDefinition","jsonrpc":"2.0","params":{"textDocument":{"uri":"file://localhost/home/user/project/src/app.gleam"},"position":{"line":36,"character":19}},"id":"92"}Content-Length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"new"}Content-Length: 205
Content-Type: application/vscode-jsonrpc; charset=utf-8

{
  "params": {
    "changes": [
      {
        "uri": "file:///C:/Users/me/project/src/app.gleam",
        "type": 2
      }
    ]
  },
  "jsonrpc": "2.0",
  "method": "workspace/didChangeWatchedFiles"
}