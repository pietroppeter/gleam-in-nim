## port-of: test-package-compiler/src/tests.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
#
# The package compiler's tests (Gleam v1.19.2), translated: each compiles a
# case of tests/data/package_compiler/cases/ with the harness and compares
# the overview of what was written with upstream's snapshot.
import std/[strutils, tables, unittest]
import ./package_compiler_harness

# -- tests.rs ---------------------------------------------------------------------

const simpleCases = [
  "alias_unqualified_import", "dev_importing_test", "duplicate_module",
  "duplicate_module_dev", "duplicate_module_test_dev", "empty_module_warning",
  "erlang_app_generation", "erlang_app_generation_with_argument", "erlang_bug_752",
  "erlang_empty", "erlang_escape_names", "erlang_import", "erlang_import_shadowing_prelude",
  "erlang_nested", "erlang_nested_qualified_constant", "errors_from_related_modules",
  "errors_from_related_skipped_modules", "errors_from_unrelated_modules", "hello_joe",
  "import_cycle", "import_cycle_multi", "import_shadowed_name_warning", "imported_constants",
  "imported_external_fns", "imported_record_constructors", "javascript_d_ts",
  "javascript_empty", "javascript_import", "javascript_sourcemaps",
  "not_overwriting_erlang_module", "opaque_type_accessor", "opaque_type_destructure",
  "overwriting_erlang_module", "src_importing_dev", "src_importing_test",
  "unknown_module_field_in_constant", "unknown_module_field_in_expression",
  "unknown_module_field_in_import", "variable_or_module"]

suite "package compiler":
  for name in simpleCases:
    test name:
      check runPackageCompiler(name).strip(leading = false) == snapshot(name)

  test "src_only":
    var compiler = newTestHarness()
    # This one should fail due to the type errors in test/ and dev/.
    check not compiler.compile(forPackage("src_only")).isOk
    # This one should succeed
    var arguments = forPackage("src_only")
    arguments.noDev = true
    check compiler.compile(arguments).isOk
    check compiler.intoSnapshot.strip(leading = false) == snapshot("src_only")

  test "otp_app_override":
    var compiler = newTestHarness()
    var arguments = forPackage("otp_app_override")
    arguments.otpAppOverrides["hpack_erl"] = "hpack"
    arguments.otpAppOverrides["uuid_erl"] = "uuid"
    check compiler.compile(arguments).isOk
    check compiler.intoSnapshot.strip(leading = false) == snapshot("otp_app_override")
