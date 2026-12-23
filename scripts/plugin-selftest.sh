#!/bin/bash
# Runs the plugin self-test inside a Debug build (Sources/App/PluginSelfTest.swift):
# installs the three example plugins, puts their actions on the ring, checks which
# show for real selections, runs them (the web summary uses your AI model, the
# Claude Code example runs `claude -p` once), switches one off, draws the settings
# page, and removes everything again.
#
#   stop every running QDuo (they share the config and the plugins folder)
#   back up ~/.config/qduo/config.json
#   run the self-test; it prints PASS / FAIL lines and quits
#   put the config file back byte for byte (checked by its hash)
#
# Usage: scripts/plugin-selftest.sh <QDuo-Debug.app> [report folder]
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:?usage: $0 <QDuo-Debug.app> [report folder]}"
REPORT="${2:-$(mktemp -d)}"
mkdir -p "$REPORT"
EXE="$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
CONFIG="$HOME/.config/qduo/config.json"

scripts/stop-qduo.sh >/dev/null
BACKUP="$REPORT/config-backup.json"
cp -p "$CONFIG" "$BACKUP"
BEFORE=$(shasum -a 256 "$CONFIG" | cut -d' ' -f1)

"$EXE" --plugin-selftest "$PWD/plugins/examples" "$REPORT" 2>/dev/null | grep -E '^(PASS|FAIL|ALL PASSED|[0-9]+ FAILED)'
STATUS=${PIPESTATUS[0]}

if [ "$(shasum -a 256 "$CONFIG" | cut -d' ' -f1)" != "$BEFORE" ]; then
    cp -p "$BACKUP" "$CONFIG"
fi
[ "$(shasum -a 256 "$CONFIG" | cut -d' ' -f1)" = "$BEFORE" ] && echo "config: restored as it was" || { echo "config: COULD NOT RESTORE — the backup is $BACKUP"; exit 2; }
echo "report: $REPORT"
exit "$STATUS"
