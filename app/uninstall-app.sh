#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Moves RotomISH.app from ~/Applications to the Trash. No sudo. The driver in your EFI is not touched.
set -euo pipefail
dest="$HOME/Applications/RotomISH.app"
id=org.g8hackintosh.RotomISH.Companion
stop() { echo "$1"; echo "Nothing was changed."; exit 1; }
[ -d "$dest" ] || stop "RotomISH is not in ~/Applications."
[ "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")" = "$id" ] || stop "Unexpected bundle identifier."
if ioreg -r -c TabletSwitch -d1 -w0 | grep -q '"TabletMode" = Yes'; then
  stop "The laptop is folded. Open it to laptop position, then run this again."
fi
# macOS lets only the app itself remove its login item.
if "$dest/Contents/MacOS/RotomISH" --status 2>/dev/null | grep -q '^Opens at login: true$'; then
  stop "First click the RotomISH icon in the menu bar and switch off \"Open at login\". Then run this again."
fi
running() { pgrep -f 'RotomISH\.app/Contents/MacOS/RotomISH' >/dev/null; }
if running; then
  osascript -e "if application id \"$id\" is running then tell application id \"$id\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 40); do running || break; sleep 0.25; done
  if running; then stop "RotomISH is still open. Quit it from its menu, then run this again."; fi
fi
mv "$dest" "$HOME/.Trash/RotomISH $(date +%Y%m%d-%H%M%S).app"
echo "RotomISH.app is in the Trash."
echo "Its settings and backups stay. To remove the settings too:  defaults delete $id"
echo "Then remove RotomISH from Accessibility and Input Monitoring in System Settings > Privacy & Security."
