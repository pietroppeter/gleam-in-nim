#!/bin/sh
# Rebuilds the data of the post "The compiler in the browser" (docs/devlog/compiler_in_the_browser.nim).
# Needs gleam_stdlib in .corpus-cache (nim r tools/corpus.nim fetch) and Node.
set -e
cd "$(dirname "$0")/../../../.."
D=docs/devlog/data/compiler_in_the_browser
STDLIB=.corpus-cache/gleam-lang__stdlib/src
mkdir -p build/browser

# gleam_stdlib compiled ahead of time by the C build of the port: what the page carries
nim r -d:release --hints:off tools/playground.nim library $STDLIB $D/library.json
nim r -d:release --hints:off tools/playground.nim modules $STDLIB build/browser/stdlib.json

# the same code on both backends: upstream's way and the playground's, timed
nim c -d:release --hints:off -o:build/browser/speed-c $D/speed.nim
nim js -d:danger -d:nodejs --hints:off -o:build/browser/speed.js $D/speed.nim
{ build/browser/speed-c build/browser/stdlib.json $D/library.json
  node build/browser/speed.js build/browser/stdlib.json $D/library.json; } > $D/speed.jsonl

# every package of the corpus that fits, compiled on both backends and compared
nim r -d:release --hints:off tools/browsercheck.nim | tail -n 3 > $D/browsercheck.txt

# the trap of the field named `constructor`, on both backends
nim c --hints:off -o:build/browser/constructor-c $D/constructor.nim
nim js -d:nodejs --hints:off -o:build/browser/constructor.js $D/constructor.nim
{ echo "C: $(build/browser/constructor-c)"; echo "JavaScript: $(node build/browser/constructor.js)"; } > $D/constructor.txt
