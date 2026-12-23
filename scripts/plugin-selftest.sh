#!/bin/bash
# Runs the plugin self-test inside a Debug build (Sources/App/PluginSelfTest.swift):
# installs the three example plugins, puts their actions on the ring, checks which
# show for real selections, runs them (the web summary uses your AI model, the
# Claude Code example runs `claude -p` once), switches one off, draws the settings
# page, and removes everything again.
#
# It runs isolated (QDUO_SELFTEST_ROOT): its own config file (a copy of yours, for
# your AI model settings), its own plugins folder and record, its own keychain
# names. Your installed plugins, your config and a running QDuo are not touched;
# the script checks afterwards that your config file is byte for byte the same.
#
# Usage: scripts/plugin-selftest.sh <QDuo-Debug.app> [report folder]
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:?usage: $0 <QDuo-Debug.app> [report folder]}"
REPORT="${2:-$(mktemp -d)}"
mkdir -p "$REPORT"
EXE="$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
CONFIG="$HOME/.config/qduo/config.json"
BEFORE=$(shasum -a 256 "$CONFIG" | cut -d' ' -f1)

ROOT="$(mktemp -d)"
mkdir -p "$ROOT/config"
cp "$CONFIG" "$ROOT/config/config.json"
# The copy starts with none of your ring actions or plugin settings.
python3 - "$ROOT/config/config.json" <<'PY'
import json, sys
path = sys.argv[1]
doc = json.load(open(path))
doc["actions"] = []
doc.pop("plugins", None)
json.dump(doc, open(path, "w"), ensure_ascii=False, indent=2)
PY

QDUO_SELFTEST_ROOT="$ROOT" "$EXE" --plugin-selftest "$PWD/plugins/examples" "$REPORT" 2>/dev/null \
    | grep -E '^(PASS|FAIL|note|ALL PASSED|[0-9]+ FAILED)'
STATUS=${PIPESTATUS[0]}
rm -rf "$ROOT"

[ "$(shasum -a 256 "$CONFIG" | cut -d' ' -f1)" = "$BEFORE" ] && echo "your config: untouched" || { echo "your config: CHANGED"; STATUS=2; }
echo "report: $REPORT"
exit "$STATUS"
