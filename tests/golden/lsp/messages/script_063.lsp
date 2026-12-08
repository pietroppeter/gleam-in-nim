content-length: 175

{"method":"textDocument/typeDefinition","id":1007112589,"params":{"textDocument":{"uri":"file:///home/user/my%20project/src/app.gleam"},"position":{"line":10,"character":55}}}Content-Length: 253

{
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/a%2Fb.gleam"
    },
    "position": {
      "line": 36,
      "character": 70
    }
  },
  "id": 576957704,
  "method": "textDocument/typeDefinition",
  "jsonrpc": "2.0"
}Content-Length: 192

{"id":"abc","jsonrpc":"2.0","method":"textDocument/formatting","params":{"textDocument":{"uri":"file://LOCALHOST/home/user/project/src/app.gleam"},"options":{"tabSize":2,"insertSpaces":true}}}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 50

{
  "jsonrpc": "2.0",
  "method": "$/port/pause"
}CONTENT-LENGTH: 267

{"method": "textDocument/codeAction", "jsonrpc": "2.0", "id": "abc", "params": {"textDocument": {"uri": "file:///home/user/café/src/menu.gleam"}, "range": {"start": {"line": 22, "character": 7}, "end": {"line": 21, "character": 57}}, "context": {"diagnostics": []}}}Content-Length: 241

{"method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///home/user/caf%C3%A9/src/menu.gleam","languageId":"gleam","version":4,"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}},"jsonrpc":"2.0"}content-length: 399

{
  "method": "textDocument/codeAction",
  "id": 625410307,
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/nested/../app.gleam"
    },
    "range": {
      "start": {
        "line": 39,
        "character": 67
      },
      "end": {
        "line": 40,
        "character": 13
      }
    },
    "context": {
      "diagnostics": []
    }
  },
  "jsonrpc": "2.0"
}content-length: 75

{"params":{"anything":[1,2,3]},"method":"workspace/symbol","id":1512532503}Content-Type: application/vscode-jsonrpc; charset=utf-8
Content-Length: 72

{
  "jsonrpc": "2.0",
  "method": "$/port/progress",
  "params": "new"
}Content-Length: 303

{"params":{"textDocument":{"uri":"file:///C:/Users/me/project/src/app.gleam","version":82},"contentChanges":[{"text":"fn wobble() { todo }"},{"range":{"start":{"line":37,"character":52},"end":{"line":21,"character":13}},"text":"fn wobble() { todo }"}]},"method":"textDocument/didChange","jsonrpc":"2.0"}Content-Length: 47

{"id":"92","method":"shutdown","jsonrpc":"2.0"}Content-Length: 33

{"method":"exit","jsonrpc":"2.0"}