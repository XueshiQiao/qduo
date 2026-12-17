#!/bin/bash
# Build and run the image probe (Tools/ImageProbe): logs what macOS hands over
# when an image is copied, dragged, or pointed at. See Tools/ImageProbe/README.md.
#   scripts/image-probe.sh              run until Ctrl-C
#   scripts/image-probe.sh --selftest   check the dumper and the privacy masking
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
swiftc -O -swift-version 5 -o build/image-probe Tools/ImageProbe/*.swift
OUT="build/image-probe-runs/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
echo "log: $OUT/probe.log"
exec build/image-probe --out "$PWD/$OUT" "$@"
