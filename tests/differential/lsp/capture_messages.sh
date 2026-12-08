#!/usr/bin/env bash
# Records what upstream's language server does with streams of LSP messages:
# the message buffer (messages.rs), the progress reporter (progress.rs) and
# the crate lsp-server under them, and the paths of file URLs (gen_urls.py). gen_messages.py writes the streams into
# tests/golden/lsp/messages, port_trace.rs (added to the language server of
# the oracle copy, with an accessor on `MessageBuffer`) writes a .trace
# beside each, and tests/test_messages.nim replays them through the port.
#
# OUT, COUNT, URLS and SEED record other streams elsewhere (MESSAGES_DIR=OUT
# nim r tests/test_messages.nim replays them). Needs cargo, python3 and the pinned source (bash reference/fetch.sh).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
root="$(cd ../../.. && pwd)"
../parse/build.sh
copy="$root/build/parse-oracle/gleam/language-server/src"
cp "$root/reference/gleam/language-server/src/lib.rs" "$copy/lib.rs"
cp "$root/reference/gleam/language-server/src/messages.rs" "$copy/messages.rs"
cp port_trace.rs "$copy/port_trace.rs"
printf '\n#[cfg(test)]\nmod port_trace;\n' >> "$copy/lib.rs"
cat >> "$copy/messages.rs" <<'RS'

#[cfg(test)]
impl MessageBuffer {
    pub fn is_empty_for_port_trace(&self) -> bool {
        self.messages.is_empty()
    }
}
RS
out="${OUT:-$root/tests/golden/lsp/messages}"
rm -rf "$out"
python3 gen_messages.py "$out" "${COUNT:-150}" "${SEED:-1912}"
python3 gen_urls.py "$out/urls.jsonl" "${URLS:-2000}" "${SEED:-1912}"
(cd "$copy/.." && MESSAGE_SCRIPTS="$out" MESSAGE_URLS="$out/urls.jsonl" \
  cargo test --quiet -p gleam-language-server -- --test-threads=1 port_trace)
echo "$(ls "$out"/*.trace | wc -l) traces in tests/golden/lsp/messages"
