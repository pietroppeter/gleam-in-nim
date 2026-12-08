#!/bin/sh
# Regenerates the data of the post "Reading the command line": the port's gleam
# (build/gleamc) and the reference binary on every command line of tools/clicheck.nim.
# Needs GLEAM_BIN (the reference gleam 1.19.2) and Erlang/OTP 27 or later on the PATH.
set -e
cd "$(dirname "$0")/../../../.."
nim c -d:release -o:build/gleamc tools/gleamc.nim
nim r tools/clicheck.nim --verbose > docs/devlog/data/reading_the_command_line/clicheck.txt
