#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

DESTINATION="${DESTINATION:-platform=iOS Simulator,name=iPhone 16,OS=18.1}"
DERIVED="${DERIVED_DATA:-$ROOT/DerivedData}"

if [[ ! -d LocalReader.xcodeproj ]]; then
  bash "$ROOT/scripts/generate_project.sh"
fi

xcodebuild \
  -project LocalReader.xcodeproj \
  -scheme LocalReader \
  -configuration Debug \
  -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED" \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO \
  build
