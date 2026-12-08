Content-Type: application/vscode-jsonrpc; charset=utf-8
content-length: 245

{"params":{"textDocument":{"uri":"file:\\\\\\home\\user\\project\\src\\app.gleam","languageId":"gleam","version":2,"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}},"method":"textDocument/didOpen","jsonrpc":"2.0"}content-length: 133

{"jsonrpc": "2.0", "method": "textDocument/didClose", "params": {"textDocument": {"uri": "FILE:///home/user/project/src/app.gleam"}}}Content-Length: 213
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method": "textDocument/didOpen", "params": {"textDocument": {"uri": "file:///home/user/project/src/app.gleam#fragment", "languageId": "gleam", "version": 9, "text": "// tab\there, quote \" and backslash \\\n"}}}content-length: 41
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 207

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:\\\\\\home\\user\\project\\src\\app.gleam","version":44},"contentChanges":[{"text":"emoji \ud83d\ude00 and \u00e8"}]}}CONTENT-LENGTH: 166

{
  "params": {
    "textDocument": {
      "uri": "file:///home/user/my%20project/src/app.gleam"
    }
  },
  "jsonrpc": "2.0",
  "method": "textDocument/didClose"
}content-length: 64

{"jsonrpc": "2.0", "method": "$/port/progress", "params": "new"}content-length: 309

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"  file:///home/user/project/src/app.gleam\t","version":42},"contentChanges":[{"text":"fn wobble() { todo }"},{"range":{"start":{"line":-1,"character":0},"end":{"line":27,"character":34}},"text":"pub fn main() {\n  1\n}\n"}]}}content-length: 61

{"jsonrpc":"2.0","method":"$/port/progress","params":"begin"}CONTENT-LENGTH: 199

{
  "params": {
    "textDocument": {
      "uri": "https://example.com/app.gleam",
      "version": 15
    },
    "contentChanges": []
  },
  "jsonrpc": "2.0",
  "method": "textDocument/didChange"
}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 51

{"error":{"code":-32601,"message":"no"},"id":"abc"}Content-Length: 36

{"method":"initialized","params":{}}Content-Length: 169

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file://LOCALHOST/home/user/project/src/app.gleam","version":14},"contentChanges":[]},"method":"textDocument/didChange"}CONTENT-LENGTH: 111

{"method": "textDocument/didSave", "params": {"textDocument": {"uri": "file:///home/user/project/gleam.toml"}}}Content-Length: 131

{"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":"file:///home/user/café/src/menu.gleam"}},"id":1223030955}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 157

{"params":{"textDocument":{"uri":"file:///home/user/project/gleam.toml"},"position":{"line":15,"character":2}},"id":1876492945,"method":"textDocument/hover"}Content-Length: 28
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"$/cancelRequest"}Content-Length: 39

{"method":"$/setTrace","jsonrpc":"2.0"}Content-Type: application/vscode-jsonrpc; charset=utf-8
Content-Length: 169

{"params":{"textDocument":{"uri":"file:///home/user/project/src/a%2Fb.gleam"},"options":{"tabSize":2,"insertSpaces":true}},"method":"textDocument/formatting","id":"a b"}CONTENT-LENGTH: 209

{"id":"id-7","params":{"files":[{"oldUri":"file://LOCALHOST/home/user/project/src/app.gleam","newUri":"file:///home/user/project/src/app.gleam#fragment"}]},"method":"workspace/willRenameFiles","jsonrpc":"2.0"}