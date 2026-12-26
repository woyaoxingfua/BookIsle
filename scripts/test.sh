#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

DESTINATION="${DESTINATION:-platform=iOS Simulator,name=iPhone 16,OS=18.1}"
DERIVED="${DERIVED_DATA:-$ROOT/DerivedData}"

COMMON_ARGS=(
  test
  -project LocalReader.xcodeproj
  -scheme LocalReader
  -configuration Debug
  -destination "$DESTINATION"
  -derivedDataPath "$DERIVED"
  ONLY_ACTIVE_ARCH=YES
  CODE_SIGNING_ALLOWED=NO
)

if [[ "${ONLY_CORE:-0}" == "1" ]]; then
  xcodebuild "${COMMON_ARGS[@]}" -only-testing:LocalReaderTests
else
  xcodebuild "${COMMON_ARGS[@]}"
fi
