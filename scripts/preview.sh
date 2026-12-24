#!/bin/bash
# Build a signed app to try on this Mac, from any branch. Nothing is published.
#
# It has the released app's bundle ID and signature, so it uses the same
# settings and the permissions already granted. Its version sorts after the
# last release and before the next minor one, so the next real update replaces it.
#
# Usage:   scripts/preview.sh [output.app]
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${1:-.build/preview/WindowPilot.app}"
LAST="$(sed -n 's/.*cliVersion = "\([0-9]*\.[0-9]*\)\..*/\1/p' Sources/CLI/Version.swift)"
mkdir -p "$(dirname "$APP")"
swift build -c release
scripts/assemble.sh "$APP" "${LAST}.99"
echo "Built $APP (${LAST}.99, $(git rev-parse --short HEAD))"
