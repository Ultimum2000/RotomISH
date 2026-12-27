#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Builds both variants of the app and runs their self-tests. No sudo, installs nothing.
set -euo pipefail
cd "$(dirname "$0")"
L=$(mktemp -d); trap 'rm -rf "$L"' EXIT
bash App/build.sh release >"$L/release" 2>&1 & a=$!
bash App/build.sh debug >"$L/debug" 2>&1 & b=$!
bad=0; wait $a || bad=1; wait $b || bad=1
cat "$L/release" "$L/debug"
[ "$bad" = 0 ]
for d in build build-debug; do App/$d/RotomISH.app/Contents/MacOS/RotomISH --self-test; done
shasum -a 256 App/build*/RotomISH.app/Contents/MacOS/RotomISH App/build*/RotomISH.app/Contents/Info.plist > SHA256SUMS
cat SHA256SUMS
