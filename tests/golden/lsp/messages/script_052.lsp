CONTENT-LENGTH: 822

{
  "jsonrpc": "2.0",
  "params": {
    "textDocument": {
      "uri": "file:///home/user/project/src/odd name {1}.gleam",
      "version": 88
    },
    "contentChanges": [
      {
        "text": "pub fn main() {\n  1\n}\n"
      },
      {
        "range": {
          "start": {
            "line": 25,
            "character": 19
          },
          "end": {
            "line": 15,
            "character": 12
          }
        },
        "text": ""
      },
      {
        "range": {
          "start": {
            "line": 1,
            "character": 77
          },
          "end": {
            "line": 35,
            "character": 22
          }
        },
        "text": "import gleam/io\n\npub fn main() {\n  io.println(\"Hello, Joe!\")\n}\n"
      }
    ]
  },
  "method": "textDocument/didChange"
}Content-Length: 32

{"id":"a b","method":"shutdown"}content-length: 33

{"method":"exit","jsonrpc":"2.0"}