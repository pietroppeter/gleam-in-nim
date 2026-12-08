## port-part-of: compiler-core/src/metadata/tests.rs
## (the values of all 56 tests, replayed from the bytes upstream encodes)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/metadata/tests.rs.

## Upstream builds a `ModuleInterface` in each test, encodes it, decodes it
## and compares. Here the values come from upstream itself: the bytes each
## test encodes are in tests/data/metadata (written by
## tests/differential/metadata/dump_upstream_tests.sh). The port reads each,
## writes it again, and reads that back the same; tools/metadatacheck.nim
## also has the reference read the port's bytes. The two tests about the
## ids of type variables check what `decode` makes of them.
import std/[os, options, tables, unittest]
import ../src/gleam_in_nim/[metadata, typ, uid]
import ../src/gleam_in_nim/typ/module_interface

const fixtures = currentSourcePath().parentDir / "data" / "metadata"

proc load(name: string): seq[uint8] =
  cast[seq[uint8]](readFile(fixtures / name & ".cache"))

func generic(t: Type): uint64 =
  doAssert t.kind == tpVar and t.vVar.typ.kind == tvGeneric
  t.vVar.typ.vGeneric.id

suite "metadata/tests.rs":
  test "every Nim type has the serde shape of its Rust type":
    checkShapes()

  var count = 0
  for path in walkFiles(fixtures / "*.cache"):
    inc count
    let name = path.extractFilename.changeFileExt("")
    test name:
      let bytes = cast[seq[uint8]](readFile(path))
      let module = decodeWithoutRemap(bytes)
      let again = encode(module)
      # A map of two entries or more may come back in another order.
      check again.len == bytes.len
      check encode(decodeWithoutRemap(again)) == again
      check metadata.decode(bytes, newUniqueIdGenerator()).isSome

  test "all the upstream tests are replayed":
    check count == 56

  test "type_variable_ids_in_constructors_are_shared (ids)":
    let module = metadata.decode(load("type_variable_ids_in_constructors_are_shared"),
                                 newUniqueIdGenerator()).get
    let constructors = module.typesValueConstructors["SomeType"]
    check constructors.typeParametersIds == @[0'u64, 1, 2]
    let parameters = constructors.variants[0].parameters
    check parameters[0].typ.generic == 2
    check parameters[2].typ.vTuple.elements[0].generic == 0
    check parameters[2].typ.vTuple.elements[1].generic == 1

  test "module_with_type_links (the link is gone)":
    let module = metadata.decode(load("module_with_type_links"), newUniqueIdGenerator()).get
    let t = module.types["SomeType"].typ
    check t.kind == tpNamed
    check t.vNamed.name == "Int"

  test "not a module":
    check metadata.decode(@[1'u8, 2, 3], newUniqueIdGenerator()).isNone
