#!/bin/bash
# Builds release and debug kexts and runs the driver tests. No sudo, installs nothing, no restart.
set -euo pipefail
cd "$(dirname "$0")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
bash RotomISH/build.sh
bash RotomISH/build.sh debug
if [ -n "${ROTOM_CAPTURE_ROOT:-}" ]; then
  export ROTOM_WALK="$ROTOM_CAPTURE_ROOT/ubuntu-20261206-1707/posture-walk.log"
  test -s "$ROTOM_WALK" || { echo "Missing replay data" >&2; exit 1; }
  echo "Private replay, including actual descriptor matching"
else
  unset ROTOM_CAPTURE_ROOT
  export ROTOM_WALK="$T/walk"
  python3 tests/fixtures.py > "$ROTOM_WALK"
  echo "Generated data. Valid descriptor matches are simulated."
fi
for variant in release debug; do
  flags=()
  if [ "$variant" = debug ]; then flags=(-DROTOM_DEBUG); fi
  echo "Testing $variant"
  for t in bus descriptors stream probe direct input extras light; do
    xcrun clang++ ${flags[@]+"${flags[@]}"} -std=c++17 -fsanitize=address,undefined -fno-sanitize-recover=all "tests/$t.cpp" -o "$T/$t"
    "$T/$t" | tail -1
  done
done
for b in build build-debug; do xcrun dwarfdump --uuid RotomISH/$b/RotomISH.kext/Contents/MacOS/RotomISH; done
shasum -a 256 RotomISH/build{,-debug}/RotomISH.kext/Contents/{Info.plist,MacOS/RotomISH} > SHA256SUMS
cat SHA256SUMS
