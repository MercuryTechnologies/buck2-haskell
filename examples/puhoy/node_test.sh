#!/usr/bin/env bash
# puhoy built with GHC's wasm backend, as a WASI command, run in Node.js.
# usage: node_test.sh NODE RUN_WASI_MJS MODULE.wasm
set -euo pipefail
out="$("$1" "$2" "$3")"
[ "$out" = "Puhoy there!" ] || { echo "FAIL: got: $out"; exit 1; }
echo "PASS: $out"
