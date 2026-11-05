#!/bin/bash
# Run all macuake tests: unit tests (SPM).
# XCUITests run separately from Xcode IDE.
#
# Usage:
#   scripts/test-all.sh

set -uo pipefail
cd "$(dirname "$0")/.."

EXIT=0

echo "=== Unit Tests (SPM) ==="
bash scripts/run-tests.sh
if [ $? -ne 0 ]; then EXIT=1; fi

echo ""
echo "=== XCUITests ==="
echo "  Run from Xcode: open Macuake.xcodeproj → Cmd+U"
echo ""

exit $EXIT
