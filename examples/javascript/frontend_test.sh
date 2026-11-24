#!/usr/bin/env bash
# Load the counter page in headless Chromium with `?selftest`, which makes
# the page click its button three times, and check the page it renders.
# usage: frontend_test.sh BUNDLE_DIR CHROMIUM
set -euo pipefail
bundle="$1"
chromium="$2"
home="$(mktemp -d)"
trap 'rm -rf "$home"' EXIT
dom="$(HOME="$home" "$chromium" --headless --no-sandbox --disable-gpu \
  --virtual-time-budget=10000 --dump-dom \
  "file://$(realpath "$bundle")/index.html?selftest" 2>/dev/null)"
fail() { echo "FAIL: $1"; echo "$dom"; exit 1; }
grep -q '<title>selftest done</title>' <<<"$dom" || fail "the page did not finish its self-test"
grep -q 'Hello, the browser, from a splice' <<<"$dom" || fail "no heading from the splice"
grep -q '<span id="count">3</span>' <<<"$dom" || fail "the count is not 3"
grep -q '<li>click 3</li>' <<<"$dom" || fail "no line for the third click"
echo "PASS: the page rendered, and counted three clicks"
