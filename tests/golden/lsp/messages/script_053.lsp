Content-Length: 153

{"params":{"textDocument":{"uri":"file:///home/user/project/src/..","version":58},"contentChanges":[]},"jsonrpc":"2.0","method":"textDocument/didChange"}Content-Length: 111

{"method":"textDocument/didSave","params":{"textDocument":{"uri":"file:///home/user/project/src/a%2Fb.gleam"}}}Content-Length: 345

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/","version":10},"contentChanges":[{"text":"control \u0001\u001f end\r\n"},{"range":{"start":{"line":-1,"character":0},"end":{"line":11,"character":29}},"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}]}}Content-Length: 209

{"jsonrpc": "2.0", "method": "textDocument/rename", "id": 1532661445, "params": {"textDocument": {"uri": "file:///c%7C/Users/me/src/app.gleam"}, "position": {"line": 34, "character": 63}, "newName": "wibble"}}content-length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"new"}CONTENT-LENGTH: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 156

{"method":"textDocument/documentSymbol","jsonrpc":"2.0","id":786322141,"params":{"textDocument":{"uri":"file:///home/user/project/src/odd name {1}.gleam"}}}CONTENT-LENGTH: 91

{"jsonrpc":"2.0","id":1116198408,"params":{"anything":[1,2,3]},"method":"workspace/symbol"}Content-Length: 82

{"jsonrpc":"2.0","params":{"value":1},"method":"workspace/didChangeConfiguration"}Content-Length: 51

{"jsonrpc":"2.0","params":{},"method":"$/setTrace"}Content-Length: 228

{"method":"textDocument/references","id":1520569956,"params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam?query=1"},"position":{"line":12,"character":71},"context":{"includeDeclaration":true}},"jsonrpc":"2.0"}content-length: 176

{"method":"textDocument/completion","id":"abc","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam"},"position":{"line":20,"character":2}}}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 271

{"params":{"textDocument":{"uri":"file:///home/user/project/gleam.toml","version":20},"contentChanges":[{"range":{"start":{"line":30,"character":38},"end":{"line":36,"character":26}},"text":"pub fn main() {\n  1\n}\n"}]},"method":"textDocument/didChange","jsonrpc":"2.0"}content-length: 134

{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"src/app.gleam","version":43},"contentChanges":[]}}CONTENT-LENGTH: 73

{"method":"workspace/didChangeConfiguration","params":{},"jsonrpc":"2.0"}Content-Length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"end"}Content-Length: 157

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file://LOCALHOST/home/user/project/src/app.gleam"}},"id":1885260072,"method":"textDocument/documentSymbol"}content-length: 254

{"jsonrpc":"2.0","id":1651281860,"params":{"textDocument":{"uri":"file:///home/user/caf%C3%A9/src/menu.gleam"},"range":{"start":{"line":18,"character":38},"end":{"line":23,"character":63}},"context":{"diagnostics":[]}},"method":"textDocument/codeAction"}Content-Type: application/vscode-jsonrpc; charset=utf-8
content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 45

{"method":"initialized","params":{"value":1}}Content-Type: application/vscode-jsonrpc; charset=utf-8
Content-Length: 184

{"method":"textDocument/didOpen","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///c%7C/Users/me/src/app.gleam","languageId":"gleam","version":2,"text":"fn wobble() { todo }"}}}Content-Type: application/vscode-jsonrpc; charset=utf-8
CONTENT-LENGTH: 74

{"id":590048050,"method":"workspace/symbol","params":{"anything":[1,2,3]}}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Type: application/vscode-jsonrpc; charset=utf-8
CONTENT-LENGTH: 202

{"params":{"files":[{"oldUri":"file:///home/user/caf%C3%A9/src/menu.gleam","newUri":"file:///home/user/my%20project/src/app.gleam"}]},"jsonrpc":"2.0","id":488060217,"method":"workspace/willRenameFiles"}CONTENT-LENGTH: 202

{"method":"textDocument/didOpen","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/..","languageId":"gleam","version":6,"text":"// tab\there, quote \" and backslash \\\n"}}}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 135

{"method":"textDocument/didClose","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam#fragment"}}}Content-Length: 50

{
  "jsonrpc": "2.0",
  "method": "$/port/pause"
}Content-Length: 260

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///c%7C/Users/me/src/app.gleam","version":75},"contentChanges":[{"range":{"start":{"line":12,"character":68},"end":{"line":35,"character":1}},"text":"","rangeLength":0}]},"method":"textDocument/didChange"}Content-Length: 199

{"method":"textDocument/didOpen","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/test/app_test.gleam","languageId":"gleam","version":0,"text":"pub fn main() {\n  1\n}\n"}}}CONTENT-LENGTH: 65

{"params":{"value":1},"method":"$/cancelRequest","jsonrpc":"2.0"}CONTENT-LENGTH: 43

{"jsonrpc": "2.0", "method": "initialized"}Content-Length: 194

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam#fragment"},"position":{"line":17,"character":78}},"method":"textDocument/typeDefinition","id":441210921}content-length: 278

{
  "method": "workspace/willRenameFiles",
  "id": 584213604,
  "params": {
    "files": [
      {
        "oldUri": "file://localhost/home/user/project/src/app.gleam",
        "newUri": "file:///home/user/project/src/nested/../app.gleam"
      }
    ]
  },
  "jsonrpc": "2.0"
}