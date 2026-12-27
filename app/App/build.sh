#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Builds RotomISH.app for Intel and Apple silicon. No sudo, installs nothing.
#   bash build.sh            release build, in build/
#   bash build.sh debug      debug build, in build-debug/. It writes its decisions to the system log, see Log.swift
set -euo pipefail
cd "$(dirname "$0")"
variant="${1:-release}"
case "$variant" in
  release) out=build; flags=() ;;
  debug) out=build-debug; flags=(-D DEBUG) ;;
  *) echo "Use: bash build.sh [release|debug]"; exit 2 ;;
esac
# Built and signed in a temporary folder: some disks add "._" files that break the signature.
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
app="$T/RotomISH.app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
for arch in x86_64 arm64; do
  # The prefix map keeps the folder names of this Mac out of the program.
  xcrun swiftc -swift-version 5 -target "$arch-apple-macos14.0" -O -whole-module-optimization ${flags[@]+"${flags[@]}"} -file-prefix-map "$PWD=." -file-prefix-map "$T=." -module-name RotomISH \
    main.swift Log.swift Migration.swift Status.swift Permissions.swift Posture.swift Tablet.swift Keyboard.swift \
    -framework ScreenCaptureKit -framework ServiceManagement -o "$T/$arch" & pids+=($!)
done
for p in "${pids[@]}"; do wait "$p"; done
lipo -create "$T/x86_64" "$T/arm64" -output "$app/Contents/MacOS/RotomISH"
strip -S -x "$app/Contents/MacOS/RotomISH"
plutil -lint "$app/Contents/Info.plist"
# Use ad hoc signatures for the public draft. Signing with a certificate is opt-in.
identity="${ROTOMISH_SIGN_NAME:--}"
codesign --force --sign "$identity" --timestamp=none "$app"
if [ "$identity" = "-" ]; then
  echo "Ad hoc signature. macOS may ask for permissions again after an update."
fi
codesign --verify --strict "$app"
mkdir -p "$out"
rm -rf "$out/RotomISH.app"
ditto --norsrc --noextattr "$app" "$out/RotomISH.app"
echo "Built: $out/RotomISH.app ($variant)"
