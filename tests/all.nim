## Runs every test: `nim r tests/all.nim`. A new test file adds its import here, one per line,
## sorted, so two branches adding tests rarely conflict.
{.warning[UnusedImport]: off.}
import test_ast
import test_ast_typed
import test_diagnostic
import test_erlang_generation
import test_erlang_term_format
import test_exhaustiveness
import test_format
import test_graphemes
import test_hexpm_version
import test_lexer
import test_lexer_golden
import test_parse
import test_parse_errors
import test_parse_extra
import test_pretty
import test_reference_tracker
import test_hydrator
import test_rust_debug
import test_source_maps
import test_src_span
import test_toml
import test_toml_parser
import test_tools
import test_typ
import test_typ_error
