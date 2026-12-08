CONTENT-LENGTH: 170

{"id":680902507,"params":{"textDocument":{"uri":"file:///home/user/caf%C3%A9/src/menu.gleam"},"position":{"line":37,"character":4}},"method":"textDocument/prepareRename"}Content-Length: 187

{"method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///home/user/project/","languageId":"gleam","version":1,"text":"pub const name = \"café ☕\"\n"}},"jsonrpc":"2.0"}CONTENT-LENGTH: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 210

{"params":{"changes":[{"uri":"FILE:///home/user/project/src/app.gleam","type":2},{"uri":"file://localhost/home/user/project/src/app.gleam","type":3}]},"method":"workspace/didChangeWatchedFiles","jsonrpc":"2.0"}Content-Length: 144

{
  "params": {
    "anything": [
      1,
      2,
      3
    ]
  },
  "id": "abc",
  "method": "textDocument/inlayHint",
  "jsonrpc": "2.0"
}CONTENT-LENGTH: 199

{"method": "textDocument/didChange", "params": {"textDocument": {"uri": "file:///c%7C/Users/me/src/app.gleam", "version": 60}, "contentChanges": [{"text": "fn wobble() { todo }"}]}, "jsonrpc": "2.0"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"new"}Content-Length: 204

{"id":170711627,"method":"textDocument/references","params":{"textDocument":{"uri":"file:///home/user/project/src/a%2Fb.gleam"},"position":{"line":8,"character":27},"context":{"includeDeclaration":true}}}Content-Type: application/vscode-jsonrpc; charset=utf-8
Content-Length: 336

{"params": {"textDocument": {"uri": "file:///home/user/project/src/..", "version": 43}, "contentChanges": [{"range": {"start": {"line": -1, "character": 0}, "end": {"line": 28, "character": 49}}, "text": "emoji 😀 and è"}, {"text": "// tab\there, quote \" and backslash \\\n"}]}, "method": "textDocument/didChange", "jsonrpc": "2.0"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 195

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/café/src/menu.gleam","version":64},"contentChanges":[{"text":"pub fn main() {\n  1\n}\n"}]},"method":"textDocument/didChange"}content-length: 51
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","params":{},"method":"$/setTrace"}content-length: 63

{"jsonrpc":"2.0","method":"$/port/progress","params":"compile"}CONTENT-LENGTH: 277

{"method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///c%7C/Users/me/src/app.gleam","version":88},"contentChanges":[{"range":{"start":{"line":18,"character":44},"end":{"line":23,"character":68}},"text":"pub const name = \"café ☕\"\n","rangeLength":4}]}}CONTENT-LENGTH: 163

{"id":768489158,"method":"textDocument/hover","params":{"textDocument":{"uri":"file:///home/user/caf%C3%A9/src/menu.gleam"},"position":{"line":10,"character":40}}}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 162

{"method":"textDocument/didSave","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/app/router.gleam"},"text":"fn wobble() { todo }"}}content-length: 773

{
  "jsonrpc": "2.0",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/./app.gleam",
      "version": 88
    },
    "contentChanges": [
      {
        "range": {
          "start": {
            "line": 8,
            "character": 28
          },
          "end": {
            "line": 13,
            "character": 14
          }
        },
        "text": "import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"
      },
      {
        "range": {
          "start": {
            "line": 7,
            "character": 36
          },
          "end": {
            "line": 12,
            "character": 55
          }
        },
        "text": "fn wobble() { todo }"
      }
    ]
  },
  "method": "textDocument/didChange"
}Content-Length: 149

{
  "params": {
    "anything": [
      1,
      2,
      3
    ]
  },
  "jsonrpc": "2.0",
  "method": "textDocument/inlayHint",
  "id": 1288473078
}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 328

{
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/app.gleam#fragment",
      "version": 27
    },
    "contentChanges": [
      {
        "text": "import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"
      }
    ]
  },
  "method": "textDocument/didChange",
  "jsonrpc": "2.0"
}CONTENT-LENGTH: 260

{
  "id": "a b",
  "method": "textDocument/rename",
  "jsonrpc": "2.0",
  "params": {
    "textDocument": {
      "uri": "file:///c%7C/Users/me/src/app.gleam"
    },
    "position": {
      "line": 35,
      "character": 75
    },
    "newName": "wibble"
  }
}