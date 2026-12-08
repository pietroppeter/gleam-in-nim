Content-Length: 190

{"method":"textDocument/prepareRename","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/my%20project/src/app.gleam"},"position":{"line":20,"character":55}},"id":1188965200}content-length: 278

{"params": {"textDocument": {"uri": "file://LOCALHOST/home/user/project/src/app.gleam"}, "range": {"start": {"line": 21, "character": 52}, "end": {"line": 37, "character": 55}}, "context": {"diagnostics": []}}, "jsonrpc": "2.0", "id": "abc", "method": "textDocument/codeAction"}CONTENT-LENGTH: 84

{"method":"workspace/didChangeWatchedFiles","params":{"changes":[]},"jsonrpc":"2.0"}Content-Length: 260

{
  "id": 1739525024,
  "jsonrpc": "2.0",
  "method": "workspace/willRenameFiles",
  "params": {
    "files": [
      {
        "oldUri": "file:///c%7C/Users/me/src/app.gleam",
        "newUri": "  file:///home/user/project/src/app.gleam\t"
      }
    ]
  }
}content-length: 173

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///C:/Users/me/project/src/app.gleam","version":63},"contentChanges":[{"text":""}]}}content-length: 256

{"jsonrpc": "2.0", "id": "abc", "params": {"textDocument": {"uri": "file:///home/user/project/"}, "range": {"start": {"line": 12, "character": 10}, "end": {"line": 28, "character": 25}}, "context": {"diagnostics": []}}, "method": "textDocument/codeAction"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 202

{"params":{"textDocument":{"uri":"file:///home/user/my%20project/src/app.gleam","languageId":"gleam","version":8,"text":"emoji \ud83d\ude00 and \u00e8"}},"jsonrpc":"2.0","method":"textDocument/didOpen"}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 209

{"method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam","languageId":"gleam","version":2,"text":"// tab\there, quote \" and backslash \\\n"}},"jsonrpc":"2.0"}Content-Length: 91

{"params":{"anything":[1,2,3]},"jsonrpc":"2.0","id":1126979255,"method":"workspace/symbol"}CONTENT-LENGTH: 60

{"jsonrpc":"2.0","method":"$/setTrace","params":{"value":1}}content-length: 59
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"$/port/progress","params":"new"}Content-Length: 207

{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///home/user/project/src/app/router.gleam","version":26},"contentChanges":[{"text":""},{"text":"emoji 😀 and è"}]}}Content-Length: 356

{"params":{"textDocument":{"uri":"file:/home/user/project/src/app.gleam","version":53},"contentChanges":[{"text":"control \u0001\u001f end\r\n"},{"text":"// tab\there, quote \" and backslash \\\n"},{"range":{"start":{"line":-1,"character":0},"end":{"line":24,"character":39}},"text":"emoji 😀 and è"}]},"jsonrpc":"2.0","method":"textDocument/didChange"}Content-Length: 41
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 231

{"jsonrpc": "2.0", "params": {"textDocument": {"uri": "file:///home/user/project/src/app.gleam", "version": 19}, "contentChanges": [{"text": "fn wobble() { todo }"}, {"text": ""}, {"text": ""}]}, "method": "textDocument/didChange"}Content-Type: application/vscode-jsonrpc; charset=utf-8
Content-Length: 254

{
  "id": 150815710,
  "method": "textDocument/documentHighlight",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/%zz.gleam"
    },
    "position": {
      "line": 18,
      "character": 60
    }
  },
  "jsonrpc": "2.0"
}