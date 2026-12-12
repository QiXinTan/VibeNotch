#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
CLT_FRAMEWORKS="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"

if [[ "$DEV_DIR" == "/Library/Developer/CommandLineTools"* ]] && [ -d "$CLT_FRAMEWORKS/Testing.framework" ]; then
  echo "==> Running Swift Testing suite (Command Line Tools toolchain)..."
  exec swift test --disable-xctest \
    -Xswiftc -F -Xswiftc "$CLT_FRAMEWORKS" \
    -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
    -Xlinker -F -Xlinker "$CLT_FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$CLT_FRAMEWORKS" \
    "$@"
else
  echo "==> Running Swift Testing suite (Xcode toolchain)..."
  exec swift test --disable-xctest "$@"
fi
