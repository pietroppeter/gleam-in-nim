## Builds every page in one program: `nim r docs/all.nim`.
## A page is a nimib notebook in docs/ or docs/devlog/; each renders when its module is
## initialised, in import order. A new page or post adds its name here (posts: one per line,
## sorted, so two branches adding a post rarely conflict).
{.warning[UnusedImport]: off.}
import index, roadmap, coverage, agents, decisions, porting
import devlog/index as devlogIndex
import devlog/elm_roots
import devlog/the_beam
import devlog/the_erlang_builder
import devlog/the_same_calls_in_bytes
import devlog/what_a_type_knows
import devlog/types_meet
import devlog/the_erlang_generator
import devlog/the_javascript_generator
import devlog/two_runtimes
import devlog/loading_a_module
import devlog/the_cache_of_a_module
import devlog/compiling_a_package
import devlog/compiling_the_corpus
import devlog/the_erlang_term_format
import devlog/how_we_work
import devlog/learning_from_rewrites
import devlog/lexer
import devlog/workflow
import devlog/gleam_and_its_people
import devlog/where_gleam_decisions_live
import devlog/a_corpus_of_real_gleam
import devlog/how_gleam_compiles
import devlog/the_error_renderer
import devlog/the_port_plan
import devlog/the_pretty_printer
import devlog/the_parser
import devlog/the_syntax_tree
import devlog/the_typed_tree
import devlog/source_maps
import devlog/what_the_reference_says
import devlog/what_a_lexer_is
import devlog/what_a_parser_is
import devlog/erlang_in_ci
import devlog/hex_versions
import devlog/names_and_scopes
import devlog/what_a_type_checker_is
import devlog/checking_a_case
import devlog/the_resolver_changes_its_mind
import devlog/what_code_generation_is
import devlog/the_formatter
import devlog/syntax_errors
import devlog/how_tidy_is_gleam
import devlog/reading_toml
import devlog/reading_toml_tables
import devlog/reading_manifest
import devlog/exhaustiveness
import devlog/inferring_expressions
import devlog/type_error_messages
import devlog/warning_messages
import devlog/pipes_and_use
import devlog/pubgrub_in_nim
import devlog/typing_case
import devlog/why_no_version_fits
import devlog/typing_a_module
import devlog/types_in_the_wild
import devlog/under_the_cursor
import devlog/what_hover_knows
import devlog/every_place_it_is_used
import devlog/the_signature_as_you_type
import devlog/renaming_without_breaking
import devlog/what_to_type_next
