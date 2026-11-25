#!/usr/bin/env bash
# Load the bouncing-balls page built with GHC's wasm backend in headless
# Chromium with `?selftest`, as bounce_test.sh does for the JavaScript one,
# served over HTTP: browsers do not load its modules from file://.
# usage: bounce_wasm_test.sh BUNDLE_DIR CHROMIUM NODE SERVE_MJS
set -euo pipefail
bundle="$1"
chromium="$2"
node="$3"
serve="$4"
home="$(mktemp -d)"
ports="$(mktemp)"
"$node" "$serve" "$bundle" > "$ports" &
server=$!
trap 'kill $server 2>/dev/null; rm -rf "$home" "$ports"' EXIT
for _ in $(seq 50); do [ -s "$ports" ] && break; sleep 0.1; done
port="$(head -1 "$ports")"
dom="$(HOME="$home" "$chromium" --headless --no-sandbox --disable-gpu \
  --virtual-time-budget=10000 --dump-dom \
  "http://127.0.0.1:$port/index.html?selftest" 2>/dev/null)"
fail() { echo "FAIL: $1"; echo "$dom"; exit 1; }
grep -q '<title>selftest done</title>' <<<"$dom" || fail "the page did not run 60 frames"
grep -q '<span id="count">5</span>' <<<"$dom" || fail "the ball count is not 5"
painted="$(sed -n 's/.*<span id="painted">\([0-9]*\)<\/span>.*/\1/p' <<<"$dom")"
[ "${painted:-0}" -gt 1000 ] || fail "too few painted pixels: ${painted:-none}"
echo "PASS: 5 balls, 60 frames, $painted pixels painted, from the wasm module"
