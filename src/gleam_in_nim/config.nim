## port-part-of: compiler-core/src/config.rs
## (so far the readers `manifest.rs` shares: package names, maps keyed by package name, paths)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-core/src/config.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/config.rs
#
# The `Deserialize` impls and `deserialize_with` functions are procs over
# `toml_de.Value` (decision 0016). The regexes are small loops.

## A package's configuration, `gleam.toml`.
import std/[options, tables]
import toml, toml_de, io, rust_debug

func isValidPackageName*(name: string): bool =
  ## `^[a-z][a-z0-9_]*$`
  if name.len == 0 or name[0] notin {'a' .. 'z'}: return false
  for c in name:
    if c notin {'a' .. 'z', '0' .. '9', '_'}: return false
  true

func isValidLicenseRef*(licence: string): bool =
  ## `^LicenseRef-[A-Za-z0-9\.-]+$`
  const prefix = "LicenseRef-"
  if licence.len <= prefix.len or licence[0 ..< prefix.len] != prefix: return false
  for c in licence[prefix.len .. ^1]:
    if c notin {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '.', '-'}: return false
  true

# mod package_name

proc readPackageName*(v: Value): string =
  ## `package_name::deserialize`: `NameVisitor`, "a package name".
  let value = readStr(v, "a package name")
  if isValidPackageName(value): return value
  spanning(v):
    fail "Package names may only contain lowercase letters, numbers, and underscores"

proc readOptionalPackageName*(v: Value): Option[string] =
  ## `package_name::optional_deserialize`: toml has no null, so `visit_some`.
  some(readPackageName(v))

# mod package_scoped_path

proc readPackageScopedPath*(v: Value): string =
  ## `package_scoped_path::deserialize`
  result = readStr(v, "a UTF-8 path string")
  let error = validateSafeRelativePath(result)
  if error.isSome:
    spanning(v):
      fail error.get

proc readOptionalPackageScopedPath*(v: Value): Option[string] =
  ## `package_scoped_path::optional_deserialize`
  some(readPackageScopedPath(v))

# mod map_with_package_name_keys

proc readMapWithPackageNameKeys*[V](v: Value, read: proc (v: Value): V): OrderedTable[string, V] =
  ## `map_with_package_name_keys::deserialize`: `DependenciesVisitor`, "a map
  ## with valid package name keys". Upstream a `HashMap`; here a table in the
  ## order of the document, which nothing upstream depends on.
  result = initOrderedTable[string, V]()
  spanning(v):
    case v.value.kind
    of dvTable:
      for key, element in v.value.vTable:
        if not isValidPackageName(key.value):
          invalidValue("string " & rustString(key.value),
            "a package name containing only lowercase letter, numbers, and underscores")
        let item = Value(value: element.value, span: element.span, content: v.content)
        entry(key, item):
          result[key.value] = read(item)
    of dvDatetime:
      # `DatetimeDeserializer`: its one key is not a package name
      invalidValue("string " & rustString("$__toml_private_datetime"),
        "a package name containing only lowercase letter, numbers, and underscores")
    of dvString, dvInteger, dvFloat, dvBoolean, dvArray:
      invalidType(v.unexpected, "a map with valid package name keys")
