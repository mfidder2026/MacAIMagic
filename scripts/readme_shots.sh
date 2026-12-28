#!/bin/bash
# Takes the pictures of the README and the release page (ReadmeShotsTests): readme_shots.sh <dir for the pictures> <data folder>
# The data folder is one of its own, with models/ (clones: cp -Rc) and benchmarks.json. No model is loaded,
# except with MACAIMAGIC_CHAT_SHOTS=<model id>: then Live and the chat, with the answers of that model.
set -euo pipefail
OUT="$(mkdir -p "$1" && cd "$1" && pwd)"; DATA="$(cd "$2" && pwd)"
cd "$(dirname "$0")/../App"
swift build --build-tests >/dev/null
BUNDLE="$(swift build --show-bin-path)/MacAIMagicTests.xctest"
# macOS reads the language of dates when a program starts: set for the test program only, and taken back
TOOL=com.apple.dt.xctest.tool
if defaults read "$TOOL" AppleLocale >/dev/null 2>&1; then echo "$TOOL has an AppleLocale of its own already"; exit 1; fi
trap 'defaults delete "$TOOL" AppleLocale 2>/dev/null || true' EXIT
TEST=testTakeThePictures; [ -n "${MACAIMAGIC_CHAT_SHOTS:-}" ] && TEST=testTakeTheChat
for l in ${LANGUAGES:-en:en_GB nl:nl_NL}; do
  defaults write "$TOOL" AppleLocale "${l#*:}"
  MACAIMAGIC_SHOT_LANGUAGE="${l%:*}" MACAIMAGIC_README_SHOTS="$OUT" MACAIMAGIC_DATA="$DATA" \
    xcrun xctest -XCTest MacAIMagicTests.ReadmeShotsTests/$TEST "$BUNDLE" 2>&1 | tee "$OUT/${l%:*}.log" | grep -E "error:|Test Case.*(passed|failed)"
done
