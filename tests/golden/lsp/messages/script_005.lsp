content-length: 96

{"params":{"anything":[1,2,3]},"id":1447309394,"jsonrpc":"2.0","method":"textDocument/codeLens"}Content-Length: 551

{"method":"textDocument/didChange","jsonrpc":"2.0","params":{"textDocument":{"uri":"file:///home/user/project/src/app.gleam?query=1","version":51},"contentChanges":[{"range":{"start":{"line":29,"character":67},"end":{"line":3,"character":2}},"text":"import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"},{"range":{"start":{"line":37,"character":14},"end":{"line":29,"character":2}},"text":"fn wobble() { todo }"},{"range":{"start":{"line":9,"character":56},"end":{"line":9,"character":52}},"text":"emoji \ud83d\ude00 and \u00e8"}]}}Content-Length: 257

{"params":{"textDocument":{"uri":"file://localhost/home/user/project/src/app.gleam"},"range":{"start":{"line":1,"character":5},"end":{"line":35,"character":77}},"context":{"diagnostics":[]}},"jsonrpc":"2.0","id":165099961,"method":"textDocument/codeAction"}