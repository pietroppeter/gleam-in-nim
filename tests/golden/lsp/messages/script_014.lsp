Content-Length: 97

{"id":1655777860,"jsonrpc":"2.0","params":{"anything":[1,2,3]},"method":"textDocument/inlayHint"}Content-Length: 59
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"$/port/progress","params":"new"}Content-Length: 240

{
  "params": {
    "textDocument": {
      "uri": "file:\\\\\\home\\user\\project\\src\\app.gleam"
    },
    "position": {
      "line": 30,
      "character": 4
    }
  },
  "id": 818120450,
  "method": "textDocument/documentHighlight"
}CONTENT-LENGTH: 141

{"params":{"changes":[{"uri":"file:///home/user/café/src/menu.gleam","type":2}]},"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles"}CONTENT-LENGTH: 241

{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam","version":19},"contentChanges":[{"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}]}}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 250

{"params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam"},"range":{"start":{"line":24,"character":19},"end":{"line":15,"character":15}},"context":{"diagnostics":[]}},"method":"textDocument/codeAction","jsonrpc":"2.0","id":676455486}content-length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 239

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file://server/C:/share/app.gleam"},"range":{"start":{"line":14,"character":69},"end":{"line":0,"character":48}},"context":{"diagnostics":[]}},"id":"id-7","method":"textDocument/codeAction"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 41

{"jsonrpc":"2.0","method":"$/port/pause"}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 813
Content-Type: application/vscode-jsonrpc; charset=utf-8

{
  "method": "textDocument/didChange",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/test/app_test.gleam",
      "version": 99
    },
    "contentChanges": [
      {
        "range": {
          "start": {
            "line": 36,
            "character": 34
          },
          "end": {
            "line": 40,
            "character": 26
          }
        },
        "text": "// tab\there, quote \" and backslash \\\n"
      },
      {
        "range": {
          "start": {
            "line": 26,
            "character": 52
          },
          "end": {
            "line": 25,
            "character": 49
          }
        },
        "text": "",
        "rangeLength": 2
      },
      {
        "text": "// tab\there, quote \" and backslash \\\n"
      }
    ]
  }
}Content-Length: 61

{"jsonrpc":"2.0","method":"$/port/progress","params":"begin"}