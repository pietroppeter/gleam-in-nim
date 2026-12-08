CONTENT-LENGTH: 42

{"id":"a b","result":null,"jsonrpc":"2.0"}content-length: 59

{"jsonrpc":"2.0","method":"$/port/progress","params":"new"}Content-Length: 161

{"params":{"textDocument":{"uri":"file://server/C:/share/app.gleam","languageId":"gleam","version":8,"text":""}},"method":"textDocument/didOpen","jsonrpc":"2.0"}Content-Length: 243

{"method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///C:/Users/me/project/src/app.gleam","version":37},"contentChanges":[{"text":"emoji 😀 and è"},{"text":"// tab\there, quote \" and backslash \\\n"}]},"jsonrpc":"2.0"}CONTENT-LENGTH: 61

{"jsonrpc":"2.0","method":"$/port/progress","params":"begin"}Content-Length: 268

{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file://server/C:/share/app.gleam","version":99},"contentChanges":[{"range":{"start":{"line":33,"character":1},"end":{"line":1,"character":41}},"text":"control \u0001\u001f end\r\n"}]}}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 74

{
  "jsonrpc": "2.0",
  "method": "$/port/progress",
  "params": "begin"
}content-length: 72

{"jsonrpc":"2.0","id":1327119125,"error":{"code":-32601,"message":"no"}}Content-Length: 366

{"method":"textDocument/didChange","params":{"textDocument":{"uri":"file:\\\\\\home\\user\\project\\src\\app.gleam","version":65},"contentChanges":[{"text":"// tab\there, quote \" and backslash \\\n"},{"range":{"start":{"line":14,"character":24},"end":{"line":11,"character":33}},"text":"control \u0001\u001f end\r\n","rangeLength":9},{"text":"emoji 😀 and è"}]}}CONTENT-LENGTH: 79

{"params":{"anything":[1,2,3]},"method":"textDocument/codeLens","id":651350093}Content-Length: 161

{
  "params": {
    "textDocument": {
      "uri": "FILE:///home/user/project/src/app.gleam"
    }
  },
  "method": "textDocument/didClose",
  "jsonrpc": "2.0"
}CONTENT-LENGTH: 203

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"  file:///home/user/project/src/app.gleam\t","version":42},"contentChanges":[{"text":"control \u0001\u001f end\r\n"}]},"method":"textDocument/didChange"}CONTENT-LENGTH: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 190

{"params":{"textDocument":{"uri":"file:///home/user/café/src/menu.gleam","version":38},"contentChanges":[{"text":"fn wobble() { todo }"}]},"method":"textDocument/didChange","jsonrpc":"2.0"}content-length: 198

{"id":"92","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/app/router.gleam"},"position":{"line":37,"character":79},"newName":"wibble"},"method":"textDocument/rename"}Content-Length: 328

{"method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///home/user/project/src/nested/../app.gleam","version":55},"contentChanges":[{"range":{"start":{"line":18,"character":55},"end":{"line":22,"character":4}},"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}]},"jsonrpc":"2.0"}CONTENT-LENGTH: 96

{"method":"textDocument/inlayHint","jsonrpc":"2.0","params":{"anything":[1,2,3]},"id":522016304}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 523

{
  "jsonrpc": "2.0",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/my%20project/src/app.gleam",
      "version": 28
    },
    "contentChanges": [
      {
        "text": "emoji 😀 and è"
      },
      {
        "range": {
          "start": {
            "line": 30,
            "character": 72
          },
          "end": {
            "line": 35,
            "character": 65
          }
        },
        "text": "emoji 😀 and è"
      }
    ]
  },
  "method": "textDocument/didChange"
}Content-Length: 160

{
  "params": {
    "textDocument": {
      "uri": "file:///home/user/café/src/menu.gleam"
    }
  },
  "method": "textDocument/didClose",
  "jsonrpc": "2.0"
}content-length: 154

{"id":198199155,"method":"textDocument/documentSymbol","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/app/router.gleam"}}}Content-Length: 179
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"id":624811940,"method":"textDocument/documentHighlight","jsonrpc":"2.0","params":{"textDocument":{"uri":"file://server/C:/share/app.gleam"},"position":{"line":7,"character":8}}}Content-Length: 71

{"id":728327847,"error":{"code":-32601,"message":"no"},"jsonrpc":"2.0"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 306

{"params":{"textDocument":{"uri":"file:///home/user/project/src/app/router.gleam","version":44},"contentChanges":[{"text":""},{"range":{"start":{"line":-1,"character":0},"end":{"line":34,"character":79}},"text":"pub const name = \"caf\u00e9 \u2615\"\n"}]},"jsonrpc":"2.0","method":"textDocument/didChange"}CONTENT-LENGTH: 203

{"method":"textDocument/didChange","params":{"textDocument":{"uri":"FILE:///home/user/project/src/app.gleam","version":95},"contentChanges":[{"text":"pub const name = \"café ☕\"\n"}]},"jsonrpc":"2.0"}