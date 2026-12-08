# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Individual contributors of toml-rs
#
# Not a port of a Gleam file: the Rust crate toml_parser 1.1.3+spec-1.1.0
# (MIT OR Apache-2.0), which Gleam reads gleam.toml and manifest.toml with,
# through the crate toml. Its modules are in toml_parser/ (decision 0015).

## TOML lexer and parser: lex the text into tokens, parse the tokens into
## events, decode keys and scalars. Errors are reported, never raised, and
## the parser always reaches the end of the input.
import toml_parser/[source, lexer, decoder, parser]
export source, lexer, decoder, parser
