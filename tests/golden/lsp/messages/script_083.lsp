CONTENT-LENGTH: 201
Content-Type: application/vscode-jsonrpc; charset=utf-8

{"jsonrpc": "2.0", "params": {"files": [{"oldUri": "file:///home/user/project/src/a%2Fb.gleam", "newUri": "file:///home/user/project/src/.."}]}, "id": 1969803633, "method": "workspace/willRenameFiles"}content-length: 177

{"method":"textDocument/prepareRename","id":1949039042,"params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam?query=1"},"position":{"line":26,"character":17}}}CONTENT-LENGTH: 253

{"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {"textDocument": {"uri": "file:///home/user/project/src/app.gleam", "version": 21}, "contentChanges": [{"text": "import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"}]}}CONTENT-LENGTH: 41

{"jsonrpc":"2.0","method":"$/port/pause"}content-length: 128

{"jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/./app.gleam"}},"method":"textDocument/didClose"}content-length: 141

{"params":{"textDocument":{"uri":"file://localhost/home/user/project/src/app.gleam"}},"method":"textDocument/documentSymbol","id":1608923855}