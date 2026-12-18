#!/bin/bash
# Runs QDuoPluginKit's tests with coverage and fails unless every line of the
# plugin system's logic is covered (docs/plugin-system.html, section 16).
#
# Excluded, by design: HostAdapters and AppAdapters (thin wrappers over system calls, covered by
# the integration tests), the two host executables' main.swift, and the test
# support target. Everything else must be at 100% of lines.
#
# Usage:
#   scripts/plugin-coverage.sh            the whole package (the final gate)
#   scripts/plugin-coverage.sh <Module>   one module while step 3 is in progress:
#                                         runs <Module>Tests and reports only
#                                         Sources/<Module>/
set -euo pipefail
cd "$(dirname "$0")/../Packages/QDuoPluginKit"
MODULE="${1:-}"

# Step 2 left every body as unimplemented(); step 3 replaces them all and then
# deletes the helper itself (its one line could never be covered).
if [ -n "$MODULE" ]; then
    PLACEHOLDERS=$(grep -rln "unimplemented()" "Sources/$MODULE" --include=*.swift | grep -v '/Unimplemented.swift$' || true)
else
    PLACEHOLDERS=$(grep -rln "unimplemented()" Sources --include=*.swift || true)
    [ -e Sources/PluginModel/Unimplemented.swift ] && PLACEHOLDERS="$PLACEHOLDERS Sources/PluginModel/Unimplemented.swift"
fi
if [ -n "$PLACEHOLDERS" ]; then
    echo "error: placeholders remain (unimplemented() or Sources/PluginModel/Unimplemented.swift):" >&2
    echo "$PLACEHOLDERS" >&2
    exit 1
fi

if [ -n "$MODULE" ]; then
    swift test --parallel --enable-code-coverage --filter "${MODULE}Tests\\."
else
    # The integration tests start the real host executables: build them first.
    swift build
    swift test --parallel --enable-code-coverage
fi

PROFDATA="$(dirname "$(swift test --show-codecov-path)")/default.profdata"
FIRST=""
OTHERS=()
# In module mode only that module's test bundle ran; the other bundles carry
# copies of the same sources with zero counts, which would read as misses.
PATTERN='*/Debug/*.xctest'
[ -n "$MODULE" ] && PATTERN="*/Debug/${MODULE}Tests.xctest"
for bundle in $(find .build -path "$PATTERN" -maxdepth 5 -type d); do
    binary="$bundle/Contents/MacOS/$(basename "$bundle" .xctest)"
    [ -f "$binary" ] || continue
    if [ -z "$FIRST" ]; then FIRST="$binary"; else OTHERS+=(-object "$binary"); fi
done
IGNORE='(Tests/|HostAdapters/|AppAdapters/|QDuoPluginHost/|QDuoConditionHost/|\.build/)'
if [ -n "$MODULE" ]; then
    # Only this module's sources; the placeholder helper is deleted at the end of step 3.
    IGNORE="(Tests/|\.build/|Unimplemented\.swift|$(ls Sources | grep -vx "$MODULE" | sed 's|^|Sources/|; s|$|/|' | paste -sd'|' -))"
fi

REPORT=$(xcrun llvm-cov report "$FIRST" ${OTHERS[@]+"${OTHERS[@]}"} -instr-profile "$PROFDATA" -ignore-filename-regex="$IGNORE")
echo "$REPORT"
# Columns of the TOTAL row: regions, missed, cover, functions, missed, executed,
# lines, missed, cover. Lines must be 100%; regions are shown for information
# (a one-line `guard … else { return }` hides its else branch from line counts).
REGIONS=$(echo "$REPORT" | awk '/^TOTAL/ {print $4}')
LINES=$(echo "$REPORT" | awk '/^TOTAL/ {print $10}')
echo "regions: $REGIONS (informational)   lines: $LINES (must be 100.00%)"
if [ "$LINES" != "100.00%" ]; then
    echo "error: line coverage is $LINES, not 100.00%. Uncovered lines (file:line):" >&2
    xcrun llvm-cov export "$FIRST" ${OTHERS[@]+"${OTHERS[@]}"} -instr-profile "$PROFDATA" -ignore-filename-regex="$IGNORE" -format=lcov \
        | awk -F'[:,]' '/^SF:/ { file = $2 } /^FN:/ { start[$3] = $2 } /^DA:/ { if ($3 == 0) print file ":" $2 }
                        /^FNDA:0,/ { print file ":" start[$3] ": a closure or function that never ran (often a ?? or && right-hand side)" }' \
        | sed "s|^$PWD/||" \
        | head -80 >&2
    exit 1
fi
echo "plugin system line coverage: 100%"
