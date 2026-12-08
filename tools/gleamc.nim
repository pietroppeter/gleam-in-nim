## gleamc: the port's `gleam`, for tools/difftest.nim and by hand. It takes
## the command line of the reference binary (`gleamc --help`), declared in
## `src/gleam_in_nim/cli/lib.nim`; a command not ported yet says so and exits
## with 1.
##
## Commands that build take the dependencies as they are
## (`downloadDependencies` in `cli/build.nim`): they read `manifest.toml` and
## expect the packages in `build/packages`, where an earlier `gleam build` put
## them. Resolving and downloading them is the step hex-client.
##
## Build it with `nim c -d:release -o:build/gleamc tools/gleamc.nim`. An error
## is printed to stderr as the reference prints it, and the exit code is 1.
import gleam_in_nim/cli/lib

main()
