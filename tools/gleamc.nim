## gleamc: the port's `gleam`, for tools/difftest.nim and by hand. It takes
## the command line of the reference binary (`gleamc --help`), declared in
## `src/gleam_in_nim/cli/lib.nim`; a command not ported yet says so and exits
## with 1.
##
## Commands that build resolve and download the dependencies first
## (`downloadDependencies` in `cli/dependencies.nim`): Hex and path
## dependencies, not yet git ones.
##
## Build it with `nim c -d:release -o:build/gleamc tools/gleamc.nim`
## (`tools/gleamc.nims` adds `-d:ssl`, to download packages over HTTPS). An error
## is printed to stderr as the reference prints it, and the exit code is 1.
import gleam_in_nim/cli/lib

main()
