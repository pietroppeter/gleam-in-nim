Content-Length: 60
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"$/setTrace","params":{"value":1}}Content-Length: 170

{
  "jsonrpc": "2.0",
  "method": "textDocument/didClose",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/app.gleam#fragment"
    }
  }
}Content-Length: 190

{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///home/user/project/src/./app.gleam","languageId":"gleam","version":2,"text":"fn wobble() { todo }"}}}