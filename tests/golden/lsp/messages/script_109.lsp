CONTENT-LENGTH: 72

{
  "jsonrpc": "2.0",
  "method": "$/port/progress",
  "params": "new"
}Content-Length: 185

{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"FILE:///home/user/project/src/app.gleam","languageId":"gleam","version":3,"text":"emoji 😀 and è"}}}Content-Type: application/vscode-jsonrpc; charset=utf-8
content-length: 376

{
  "id": 519329003,
  "method": "textDocument/codeAction",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/app.gleam#fragment"
    },
    "range": {
      "start": {
        "line": 37,
        "character": 7
      },
      "end": {
        "line": 7,
        "character": 29
      }
    },
    "context": {
      "diagnostics": []
    }
  }
}content-length: 273
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/%zz.gleam","version":28},"contentChanges":[{"range":{"start":{"line":34,"character":30},"end":{"line":3,"character":64}},"text":"pub fn main() {\n  1\n}\n"}]}}content-length: 134

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/%2e%2E/gleam.toml"}},"method":"textDocument/didClose"}CONTENT-LENGTH: 91

{"params":{"anything":[1,2,3]},"jsonrpc":"2.0","method":"workspace/symbol","id":1711746679}Content-Length: 41

{"jsonrpc":"2.0","method":"$/port/pause"}CONTENT-LENGTH: 153

{"id":459404416,"jsonrpc":"2.0","method":"textDocument/foldingRange","params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam?query=1"}}}Content-Length: 258

{"id":999412448,"params":{"textDocument":{"uri":"file:///home/user/project/src/odd name {1}.gleam"},"range":{"start":{"line":40,"character":8},"end":{"line":15,"character":21}},"context":{"diagnostics":[]}},"method":"textDocument/codeAction","jsonrpc":"2.0"}Content-Length: 208
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/%zz.gleam","version":95},"contentChanges":[{"text":"pub fn main() {\n  1\n}\n"},{"text":""}]},"method":"textDocument/didChange"}content-length: 76

{
  "jsonrpc": "2.0",
  "method": "$/port/progress",
  "params": "compile"
}CONTENT-LENGTH: 101

{"id": 1942273146, "params": {"anything": [1, 2, 3]}, "jsonrpc": "2.0", "method": "workspace/symbol"}