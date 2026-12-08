What the reference compiler's `find_node` and `find_statement` (Gleam v1.19.2, through the
`locate` section of `tests/differential/analyse`) answer at every byte of a module. Made by
`tools/locatecheck.sh golden`; do not edit.

- `lsp.txt`: the code of upstream's language server tests (`tools/locatecases.nim lsp`), one
  escaped module per line. `lsp.expected`: for each, the outcome of the analysis and, for a
  typed module, one line per run of bytes with the same answer: `START-END` and the answer
  (the variant of `Located`, its span and fields, where go to definition and go to type
  definition lead, and the statement that `find_statement` finds).
- `modules.expected`: the same for the modules of `tests/golden/infer/modules.txt`.
