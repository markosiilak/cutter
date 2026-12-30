#!/usr/bin/env bash
# Copies the compiled binary into the npm package for the current platform.
# Run before `npm publish`.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"

cargo build --release

platform="$(node -p 'process.platform + "-" + process.arch')"
ext=""
if [[ "$platform" == win32-* ]]; then ext=".exe"; fi

mkdir -p npm/bin
cp target/release/cutter "npm/bin/cutter-${platform}${ext}"
chmod +x "npm/bin/cutter-${platform}${ext}"

echo "Added npm/bin/cutter-${platform}${ext}"
echo
echo "For other platforms, cross-compile and copy the binary, e.g.:"
echo "  rustup target add x86_64-apple-darwin"
echo "  cargo build --release --target x86_64-apple-darwin"
echo "  cp target/x86_64-apple-darwin/release/cutter npm/bin/cutter-darwin-x64"
