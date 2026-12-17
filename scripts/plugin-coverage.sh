#!/bin/bash
# Runs QDuoPluginKit's tests with coverage and fails unless every line of the
# plugin system's logic is covered (docs/plugin-system.html, section 16).
#
# Excluded, by design: HostAdapters and AppAdapters (thin wrappers over system calls, covered by
# the integration tests), the two host executables' main.swift, and the test
# support target. Everything else must be at 100% of lines.
set -euo pipefail
cd "$(dirname "$0")/../Packages/QDuoPluginKit"

# Step 2 left every body as unimplemented(); step 3 replaces them all and then
# deletes the helper itself (its one line could never be covered).
PLACEHOLDERS=$(grep -rln "unimplemented()" Sources --include=*.swift || true)
if [ -n "$PLACEHOLDERS" ] || [ -e Sources/PluginModel/Unimplemented.swift ]; then
    echo "error: placeholders remain (unimplemented() or Sources/PluginModel/Unimplemented.swift):" >&2
    echo "$PLACEHOLDERS" >&2
    exit 1
fi

swift test --parallel --enable-code-coverage

PROFDATA="$(dirname "$(swift test --show-codecov-path)")/default.profdata"
FIRST=""
OTHERS=()
for bundle in $(find .build -path '*/Debug/*.xctest' -maxdepth 5 -type d); do
    binary="$bundle/Contents/MacOS/$(basename "$bundle" .xctest)"
    [ -f "$binary" ] || continue
    if [ -z "$FIRST" ]; then FIRST="$binary"; else OTHERS+=(-object "$binary"); fi
done
IGNORE='(Tests/|HostAdapters/|AppAdapters/|QDuoPluginHost/|QDuoConditionHost/|\.build/)'

REPORT=$(xcrun llvm-cov report "$FIRST" "${OTHERS[@]}" -instr-profile "$PROFDATA" -ignore-filename-regex="$IGNORE")
echo "$REPORT"
# Columns of the TOTAL row: regions, missed, cover, functions, missed, executed,
# lines, missed, cover. Lines must be 100%; regions are shown for information
# (a one-line `guard … else { return }` hides its else branch from line counts).
REGIONS=$(echo "$REPORT" | awk '/^TOTAL/ {print $4}')
LINES=$(echo "$REPORT" | awk '/^TOTAL/ {print $10}')
echo "regions: $REGIONS (informational)   lines: $LINES (must be 100.00%)"
if [ "$LINES" != "100.00%" ]; then
    echo "error: line coverage is $LINES, not 100.00%. Uncovered lines (file:line):" >&2
    xcrun llvm-cov show "$FIRST" "${OTHERS[@]}" -instr-profile "$PROFDATA" -ignore-filename-regex="$IGNORE" \
        | awk '/^\/.*\.swift:$/ { file = $0; sub(/:$/, "", file); next }
               /^ +[0-9]+\| +0\|/ { split($0, a, "|"); gsub(/ /, "", a[1]); print file ":" a[1] ":" a[3] }' \
        | head -80 >&2
    exit 1
fi
echo "plugin system line coverage: 100%"
