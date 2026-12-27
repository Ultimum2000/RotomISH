#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Puts the built app in ~/Applications and opens it. No sudo. An app that is already there is kept as a backup.
#   bash install-app.sh            release build
#   bash install-app.sh debug      debug build, which logs what it decides. Both use the same permissions.
# In a downloaded zip the app lies beside this script, and that one is installed.
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-release}" in
  release) src=App/build/RotomISH.app ;;
  debug) src=App/build-debug/RotomISH.app ;;
  *) echo "Use: bash install-app.sh [release|debug]"; exit 2 ;;
esac
if [ -d RotomISH.app ]; then src=RotomISH.app; fi
dest="$HOME/Applications/RotomISH.app"
new_id=org.g8hackintosh.RotomISH.Companion
old_id=com.g8.RotomISH.Companion           # up to 0.3.2
stop() { echo "$1"; echo "The installed app has not been replaced."; exit 1; }

# Only read hashes for the two expected paths. An empty or partial manifest must fail.
for part in Info.plist MacOS/RotomISH; do
  path="$src/Contents/$part"
  expected=$(awk -v p="$path" '$2==p {print $1}' SHA256SUMS)
  actual=$(shasum -a 256 "$path")
  [ "${actual%% *}" = "$expected" ] || stop "The app does not match SHA256SUMS."
done
[ "$(plutil -extract CFBundleIdentifier raw "$src/Contents/Info.plist")" = "$new_id" ] || stop "Wrong app identifier."
codesign --verify --strict "$src" || stop "The app's signature is broken."

# Folded, the app has the keyboard, trackpad and Dock changed. It must put them back before it is replaced.
if ioreg -r -c TabletSwitch -d1 -w0 | grep -q '"TabletMode" = Yes'; then
  stop "The laptop is folded. Open it to laptop position, then run this again."
fi

installed=""
if [ -e "$dest" ]; then
  installed=$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist" 2>/dev/null || true)
  case "$installed" in "$old_id"|"$new_id") ;; *) stop "Unrecognized application at destination." ;; esac
fi

# macOS lets only the old app remove its own login item. Left alone, there would be two.
login_note=""
if [ "$installed" = "$old_id" ]; then
  opens_at_login() { "$dest/Contents/MacOS/RotomISH" --status 2>/dev/null | grep -q '^Opens at login: true$'; }
  if opens_at_login; then
    login_note=true
    echo "One step by hand: click the RotomISH icon in the menu bar and switch off \"Open at login\"."
    echo "The new app switches it on again for itself."
    while opens_at_login; do
      read -r -p "Press Return when it is off, or type q to stop: " answer || stop "Stopped."
      [ "$answer" != q ] || stop "Stopped."
      if opens_at_login; then echo "It is still on."; fi
    done
  else
    login_note=false      # it was switched off, so it stays off
  fi
fi

# Ask it to quit normally, under either name, so it can put the Dock, trackpad and rotation back first.
running() { pgrep -f 'RotomISH\.app/Contents/MacOS/RotomISH' >/dev/null; }
if running; then
  for id in "$old_id" "$new_id"; do
    osascript -e "if application id \"$id\" is running then tell application id \"$id\" to quit" >/dev/null 2>&1 || true
  done
  for _ in $(seq 40); do running || break; sleep 0.25; done
  if running; then stop "RotomISH is still open. Quit it from its menu, then run this again."; fi
fi

mkdir -p "$HOME/Applications"
new=$(mktemp -d "$HOME/Applications/.rotomish.XXXXXX")
trap 'rm -rf "$new"' EXIT
ditto --norsrc --noextattr "$src" "$new/RotomISH.app"
codesign --verify --strict "$new/RotomISH.app"
# A downloaded app keeps its mark, so macOS still asks before it opens the first time.
mark=$(xattr -p com.apple.quarantine "$src" 2>/dev/null || true)
if [ -n "$mark" ]; then xattr -w com.apple.quarantine "$mark" "$new/RotomISH.app"; fi
if [ -e "$dest" ]; then
  backup="$HOME/Library/Application Support/RotomISH/Backups/$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$backup"
  mv "$dest" "$backup/"
  echo "Old app: $backup/RotomISH.app"
fi
mv "$new/RotomISH.app" "$dest"
codesign --verify --strict "$dest"
if [ -n "$login_note" ]; then defaults write "$new_id" oldLoginItem -bool "$login_note"; fi
echo "Installed: $dest"
if ! open "$dest"; then echo "macOS did not open it yet."; fi
if [ -n "$mark" ]; then
  echo "It is not notarized by Apple. If macOS blocks it: System Settings > Privacy & Security, scroll down, Open Anyway."
fi
if [ "$installed" != "$new_id" ]; then
  echo
  echo "macOS treats this as a new app, so allow it once in System Settings > Privacy & Security:"
  echo "  Accessibility      for typing, edge swipes and making room for the keyboard"
  echo "  Input Monitoring   for reading the touchscreen. It is asked for when the on-screen keyboard first opens"
  echo "The RotomISH menu has an Allow button while one is missing. It opens the right page and shows the app in Finder."
  echo "If an old RotomISH entry is in a list, remove it with the minus button first."
  echo "The slide animation, if you use it, also needs Screen & System Audio Recording again."
fi
