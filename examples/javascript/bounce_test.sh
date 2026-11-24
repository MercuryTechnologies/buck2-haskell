#!/usr/bin/env bash
# Load the bouncing-balls page in headless Chromium with `?selftest`, which
# makes the page add five balls and run a second of frames, and check that
# it counted them and painted the canvas.
# usage: bounce_test.sh BUNDLE_DIR CHROMIUM
set -euo pipefail
bundle="$1"
chromium="$2"
home="$(mktemp -d)"
trap 'rm -rf "$home"' EXIT
dom="$(HOME="$home" "$chromium" --headless --no-sandbox --disable-gpu \
  --virtual-time-budget=10000 --dump-dom \
  "file://$(realpath "$bundle")/index.html?selftest" 2>/dev/null)"
fail() { echo "FAIL: $1"; echo "$dom"; exit 1; }
grep -q '<title>selftest done</title>' <<<"$dom" || fail "the page did not run 60 frames"
grep -q '<span id="count">5</span>' <<<"$dom" || fail "the ball count is not 5"
painted="$(sed -n 's/.*<span id="painted">\([0-9]*\)<\/span>.*/\1/p' <<<"$dom")"
[ "${painted:-0}" -gt 1000 ] || fail "too few painted pixels: ${painted:-none}"
echo "PASS: 5 balls, 60 frames, $painted pixels painted"
