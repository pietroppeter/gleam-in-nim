content-length: 44

{"jsonrpc": "2.0", "method": "$/port/pause"}Content-Length: 59
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc":"2.0","method":"$/port/progress","params":"new"}Content-Length: 166

{"params":{"textDocument":{"uri":"file:///home/user/project/src/a%2Fb.gleam"},"position":{"line":10,"character":41}},"method":"textDocument/prepareRename","id":"abc"}Content-Length: 86

{"id":"abc","jsonrpc":"2.0","params":{"anything":[1,2,3]},"method":"workspace/symbol"}CONTENT-LENGTH: 188

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/gleam.toml","version":42},"contentChanges":[{"text":"fn wobble() { todo }"}]}}