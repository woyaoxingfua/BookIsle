#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

XCODEGEN="${XCODEGEN:-}"
if [[ -z "$XCODEGEN" ]]; then
  if command -v xcodegen >/dev/null 2>&1; then
    XCODEGEN="$(command -v xcodegen)"
  elif [[ -x "$ROOT/xcodegen" ]]; then
    XCODEGEN="$ROOT/xcodegen"
  else
    echo "未找到 xcodegen。请安装 XcodeGen 2.43.0，或把可执行文件放到 $ROOT/xcodegen。" >&2
    exit 1
  fi
fi

"$XCODEGEN" generate
echo "已生成 LocalReader.xcodeproj"
