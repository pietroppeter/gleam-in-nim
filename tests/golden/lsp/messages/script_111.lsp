CONTENT-LENGTH: 206

{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file://localhost/home/user/project/src/app.gleam","languageId":"gleam","version":4,"text":"emoji \ud83d\ude00 and \u00e8"}}}Content-Length: 72

{
  "jsonrpc": "2.0",
  "method": "$/port/progress",
  "params": "new"
}Content-Length: 44

{"method":"$/cancelRequest","jsonrpc":"2.0"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 96

{"id":916073630,"jsonrpc":"2.0","params":{"anything":[1,2,3]},"method":"textDocument/inlayHint"}Content-Length: 175
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"textDocument/completion","params":{"textDocument":{"uri":"file://server/C:/share/app.gleam"},"position":{"line":35,"character":51}},"id":1277787059,"jsonrpc":"2.0"}Content-Length: 76

{
  "jsonrpc": "2.0",
  "method": "$/port/progress",
  "params": "compile"
}Content-Length: 105

{"id": 53611153, "params": {"anything": [1, 2, 3]}, "method": "textDocument/inlayHint", "jsonrpc": "2.0"}Content-Length: 253

{
  "method": "textDocument/formatting",
  "id": "abc",
  "jsonrpc": "2.0",
  "params": {
    "textDocument": {
      "uri": "  file:///home/user/project/src/app.gleam\t"
    },
    "options": {
      "tabSize": 2,
      "insertSpaces": true
    }
  }
}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Type: application/vscode-jsonrpc; charset=utf-8
CONTENT-LENGTH: 185

{"id":109611356,"method":"textDocument/hover","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/odd name {1}.gleam"},"position":{"line":38,"character":47}}}CONTENT-LENGTH: 196

{"params": {"textDocument": {"uri": "file:/home/user/project/src/app.gleam", "languageId": "gleam", "version": 2, "text": "emoji 😀 and è"}}, "jsonrpc": "2.0", "method": "textDocument/didOpen"}content-length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"end"}content-length: 235

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"FILE:///home/user/project/src/app.gleam","version":28},"contentChanges":[{"text":"fn wobble() { todo }"},{"text":"pub const name = \"café ☕\"\n"}]},"method":"textDocument/didChange"}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 106
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"params": {"anything": [1, 2, 3]}, "id": 1559373365, "jsonrpc": "2.0", "method": "textDocument/codeLens"}CONTENT-LENGTH: 60

{"params":{"value":1},"jsonrpc":"2.0","method":"$/setTrace"}CONTENT-LENGTH: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 164

{"params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam#fragment","version":88},"contentChanges":[{"text":""}]},"method":"textDocument/didChange"}Content-Type: application/vscode-jsonrpc; charset=utf-8
Content-Length: 52

{"method":"initialized","params":{},"jsonrpc":"2.0"}CONTENT-LENGTH: 100
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"params": {"anything": [1, 2, 3]}, "method": "workspace/symbol", "id": 405144517, "jsonrpc": "2.0"}Content-Length: 41
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 152

{"id":1216655790,"params":{"textDocument":{"uri":"  file:///home/user/project/src/app.gleam\t"}},"method":"textDocument/documentSymbol","jsonrpc":"2.0"}CONTENT-LENGTH: 73

{"params":{},"method":"workspace/didChangeConfiguration","jsonrpc":"2.0"}Content-Length: 289

{"params":{"textDocument":{"uri":"file:///home/user/project/src/%zz.gleam","version":95},"contentChanges":[{"range":{"start":{"line":35,"character":64},"end":{"line":6,"character":70}},"text":"// tab\there, quote \" and backslash \\\n"}]},"method":"textDocument/didChange","jsonrpc":"2.0"}CONTENT-LENGTH: 270

{"method":"workspace/didChangeWatchedFiles","jsonrpc":"2.0","params":{"changes":[{"uri":"file:///home/user/project/src/app/router.gleam","type":2},{"uri":"file:///home/user/caf%C3%A9/src/menu.gleam","type":2},{"uri":"FILE:///home/user/project/src/app.gleam","type":2}]}}content-length: 44

{"method":"$/cancelRequest","jsonrpc":"2.0"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 73

{"method":"workspace/didChangeConfiguration","jsonrpc":"2.0","params":{}}CONTENT-LENGTH: 61

{"jsonrpc":"2.0","method":"$/port/progress","params":"begin"}CONTENT-LENGTH: 63

{"jsonrpc":"2.0","method":"$/port/progress","params":"compile"}Content-Length: 172

{"method":"textDocument/hover","id":408267826,"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///c%7C/Users/me/src/app.gleam"},"position":{"line":19,"character":24}}}Content-Length: 56

{"id":1216475205,"error":{"code":-32601,"message":"no"}}content-length: 287

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/./app.gleam","version":69},"contentChanges":[{"range":{"start":{"line":35,"character":74},"end":{"line":38,"character":27}},"text":"fn wobble() { todo }","rangeLength":8}]}}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 51

{"method":"$/setTrace","jsonrpc":"2.0","params":{}}content-length: 169

{"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":"file://localhost/home/user/project/src/app.gleam"},"text":"pub fn main() {\n  1\n}\n"}}Content-Length: 342

{"params":{"textDocument":{"uri":"file:///home/user/project/src/app/router.gleam","version":29},"contentChanges":[{"range":{"start":{"line":24,"character":32},"end":{"line":32,"character":31}},"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n","rangeLength":8}]},"method":"textDocument/didChange","jsonrpc":"2.0"}CONTENT-LENGTH: 56

{"error":{"code":-32601,"message":"no"},"id":1282376298}CONTENT-LENGTH: 152

{"method":"textDocument/didSave","params":{"textDocument":{"uri":"file:///home/user/project/src/\nsplit.gleam"},"text":"emoji \ud83d\ude00 and \u00e8"}}content-length: 161

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/"},"position":{"line":1,"character":30}},"method":"textDocument/hover","id":78084488}