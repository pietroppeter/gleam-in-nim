## port-part-of: compiler-core/src/exhaustiveness.rs
## (the case compiler; the types of the decision tree are in `exhaustiveness/in_tree.nim`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/exhaustiveness.rs.

## The case compiler: it turns the patterns of a `case` (or of a `let`) into
## a decision tree, and finds the patterns that are missing and the ones that
## can never match.
##
## The types of the decision tree are on the tree's side
## (`exhaustiveness/in_tree.nim`, included by `ast.nim`): import this module,
## or `ast`, to use them.

import ./typ
export typ
