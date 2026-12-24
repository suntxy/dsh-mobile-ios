#!/usr/bin/env bash
# Deploy helper sample for the dsh mobile file viewer.
set -euo pipefail

APP_NAME="dsh-mobile"
VERSION="${1:-0.4.3}"
BUILD_DIR="./build/${APP_NAME}"

log() {
  local level="$1"; shift
  printf '[%s] %s\n' "$level" "$*" >&2
}

if [[ ! -d "$BUILD_DIR" ]]; then
  log ERROR "missing build directory: $BUILD_DIR"
  exit 1
fi

for file in "$BUILD_DIR"/*.ipa; do
  [[ -e "$file" ]] || continue
  log INFO "uploading $(basename "$file") (v$VERSION)"
done

count=$(find "$BUILD_DIR" -name '*.dSYM' | wc -l | tr -d ' ')
echo "done: $count symbol bundles, version=$VERSION"
