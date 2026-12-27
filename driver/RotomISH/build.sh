#!/bin/bash
# Builds RotomISH.kext on macOS with the Xcode command-line SDK. No sudo needed.
#   bash build.sh          release, in build/
#   bash build.sh debug    logs to the kernel log, in build-debug/
set -euo pipefail
cd "$(dirname "$0")"
SDK=$(xcrun --sdk macosx --show-sdk-path)
KH="$SDK/System/Library/Frameworks/Kernel.framework/Headers"
B=build; FLAG=""
case "${1:-release}" in release) ;; debug) B=build-debug; FLAG="-DROTOM_DEBUG" ;; *) echo "Use: build.sh [debug]"; exit 2 ;; esac
OUT=$B/RotomISH.kext/Contents; mkdir -p "$OUT/MacOS"
CF="-arch x86_64 -mmacosx-version-min=26.5 -isysroot $SDK -I$KH -mkernel -nostdinc -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT -O2 -Wall $FLAG"
xcrun clang $CF -c kmod_info.c -o $B/kmod_info.o
xcrun clang++ $CF -fapple-kext -std=c++17 -fno-rtti -fno-exceptions -fno-builtin -c RotomISH.cpp -o $B/RotomISH.o
xcrun clang++ $CF -fapple-kext -std=c++17 -fno-rtti -fno-exceptions -fno-builtin -c ../TabletSwitch/TabletSwitch.cpp -o $B/TabletSwitch.o
# For IOHIDEventService headers, see DRIVER.md for the pinned SDK.
MAC_HEADERS="${ROTOMISH_HEADERS:-../MacKernelSDK/Headers}"
test -d "$MAC_HEADERS" || { echo "Missing MacKernelSDK headers. See DRIVER.md." >&2; exit 1; }
xcrun clang++ ${CF/-I$KH/} -I"$MAC_HEADERS" -fapple-kext -std=c++17 -fno-rtti -fno-exceptions -fno-builtin -c Light.cpp -o $B/Light.o
xcrun clang++ -arch x86_64 -mmacosx-version-min=26.5 -isysroot "$SDK" -nostdlib -Xlinker -kext -Xlinker -export_dynamic \
  $B/kmod_info.o $B/RotomISH.o $B/Light.o $B/TabletSwitch.o -lkmodc++ -lkmod -lcc_kext -o "$OUT/MacOS/RotomISH"
cp Info.plist "$OUT/Info.plist"
plutil -lint "$OUT/Info.plist"
echo "Built: $(pwd)/$B/RotomISH.kext"; shasum -a 256 $B/RotomISH.kext/Contents/MacOS/RotomISH
