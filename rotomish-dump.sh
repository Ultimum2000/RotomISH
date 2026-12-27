#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# bash rotomish-dump.sh [--logs | --logs-boot] [existing output folder]
# --logs adds our own debug messages from the last 15 minutes, --logs-boot those since startup (slower).
# Read-only checks. No upload. Discard free-form data instead of trying to redact it.
set -euo pipefail
export LC_ALL=C
umask 077
span=""
case "${1:-}" in
  --logs) span=15m; shift ;;
  --logs-boot) span=boot; shift ;;
  -*) echo "Usage: bash rotomish-dump.sh [--logs | --logs-boot] [existing output folder]" >&2; exit 2 ;;
esac
dir="${1:-$HOME/Desktop}"
[ -d "$dir" ] || { echo "Choose an existing output folder." >&2; exit 2; }
tmp=$(mktemp -d "$dir/.rotomish.XXXXXXXX")
trap 'rm -f "$tmp/report"; rmdir "$tmp"' EXIT
out="$dir/rotomish-dump-$(date +%Y%m%d-%H%M%S)-${tmp##*.}.txt"
section() { printf '\n===== %s =====\n' "$1"; }
registry() {
  awk -F '"' '
    $2 ~ /^(InitStatus|DescriptorStatus|StreamStatus)$/ {
      print $2, ($4 ~ /^(Bus ready|Complete|Both observed)$/ ? $4 : "not ready"); n++
    }
    $2 ~ /^(Attempts|DescriptorCount|ConfiguredMask|RejectedMask|AccelSamples|LightSamples|LightEvents|StreamDrops|ExtraTimeouts|ExtraStray|HingeSamples|GyroscopeSamples|GravitySamples|InclinometerSamples|CompassSamples|DeviceOrientationSamples|CompassOrientationSamples|RelativeOrientationSamples|StateValid|TabletMode|TrackpadEnabled|KeyboardEnabled|KeyboardsFound|TrackpadsFound|Events|Transitions|ReadStatus|LightReady)$/ && $3 ~ /^ = ([0-9]+|Yes|No)$/ {print $2 $3; n++}
    $2 ~ /^(Light|Accel)(Verify|Get|Set|PowerSet)$/ && $4 ~ /^status=[0-9]+ bytes=[0-9]+ report=[0-9]+ reporting=[0-9]+ power=[0-9]+$/ {print $2, $4; n++}
    END {if (!n) print "No matching state"}'
}
app_status() {
  awk '
    /^RotomISH app [0-9.]+ \([0-9]+\), (release|debug) build$/ {print}
    /^Rotation: (0|90|180|270)$/ || /^Rotation lock: (on|off)$/ {print}
    /^Touchscreen: [0-9a-f][0-9a-f][0-9a-f][0-9a-f]:[0-9a-f][0-9a-f][0-9a-f][0-9a-f] / {print $1,$2}
    /^Touchscreen: none found$/ {print}
    /^--- From the running app$/ {live=1}
    /^No answer:/ {print "No reply from a running 0.4.0 app"}
    live && /^(Opens at login: (true|false)|Tablet behaviour: (on|off))$/ {print}
    live && /^Keyboard access: Accessibility (allowed|blocked), Input Monitoring (allowed|denied|not asked yet)$/ {print}
    live && /^Keyboard: (shown|hidden),/ {print $1,$2,($0 ~ /touch direct/ ? "direct":"click fallback")}
    live && /^Keyboard counts: touch reports [0-9]+, finger presses [0-9]+, rejected [0-9]+/ {print "Touch reports",$5,"presses",$8,"rejected",int($10)}
    live && /^Keyboard room: (on|off), windows fitted [0-9]+, restored [0-9]+, refused [0-9]+/ {print "Keyboard room",$3,"fitted",$6,"restored",$8,"refused",int($10)}'
}
logs() {
  /usr/bin/log show --last 15m --style compact --predicate \
    '(process == "kernel" AND eventMessage CONTAINS "RotomISH:") OR (subsystem == "org.g8hackintosh.RotomISH" AND category == "app") OR (process == "corebrightnessd" AND eventMessage CONTAINS "AutoBrightness")' 2>/dev/null |
    awk '/org[.]g8hackintosh[.]RotomISH:app/ {app++; next} /corebrightnessd/ {brightness++; next} /RotomISH:/ {kernel++}
      END {print "Driver messages",kernel+0,"app messages",app+0,"brightness messages",brightness+0}'
}
# --logs: our own debug lines, each checked against the messages the debug builds are known to write.
# A line that matches none of them is counted, never printed.
log_lines() {
  /usr/bin/log show --last "$span" --style compact --predicate \
    '(process == "kernel" AND eventMessage BEGINSWITH "RotomISH: ") OR (subsystem == "org.g8hackintosh.RotomISH" AND category == "app")' 2>/dev/null |
    awk '
      BEGIN {
        n="[0-9]+"; h="[0-9a-f]+"; w="[A-Za-z0-9 ,.-]+"; b="(none|-?[0-9]+,-?[0-9]+ [0-9]+x[0-9]+)"; f="(true|false)"
        k="^((Light|Accel)(Get|PowerSet|Set|Verify) status=" n " bytes=" n " report=" n " reporting=" n " power=" n
        k=k "|stream: " w "|extras: [A-Za-z0-9= ]+ timeouts=" n " stray=" n
        k=k "|descriptors: " w " stage=" n " devices=" n " stored=" n " errors=" n
        k=k "|hid rx door=" h " head=" h "|hid tx door=" h " head=" h " stage=" n
        k=k "|bus: " w " phase=" n " fw=" h " tx=" n " rx=" n " clients=" n " hid=" n " attempt=" n
        k=k "|bus (rx|tx) door=" h " " h " " h "|power (on|off)|light sensor published to macOS"
        k=k "|switch: read=" h " raw=" h " events=" n "|(trackpad|keyboard) (on|off), " n " found)$"
        a="^(RotomISH app [0-9.]+ [(]" n "[)], debug build started, opens at login " f "|quitting"
        a=a "|first launch, settings copied: [A-Za-z ]+"
        a=a "|touchscreen not opened: (needs Input Monitoring|open failed 0x" h ")"
        a=a "|touchscreen reports on, " n " devices, " n " finger slots, contact IDs " f ", scan clock " f "(, no touchscreen found)?"
        a=a "|focus on (text field, AX[A-Za-z]+|something else)|typing (allowed|needs Accessibility)"
        a=a "|window leaves full screen|window at " b ", keyboard " b ", wanted " b
        a=a "|window settled at " b ", still covered (true|false|[0-9.]+)|window put back from " b " to " b
        a=a "|permission button: (Accessibility|Input Monitoring)"
        a=a "|full screen step: [A-Za-z]+"
        a=a "|keyboard hides, urgent " f ", so far: finger presses " n ", rejected " n ", clicks used " n ", dropped " n
        a=a "|keyboard shows (for a text field|on request) at the (top|bottom), frame " b
        a=a "|touch beside the keyboard, about " n "% across, " n "% down|touch on a window over the keyboard"
        a=a "|event tap for (keys and edge swipes|edge swipes): (refused|running)"
        a=a "|tablet behaviour (on|off), switch says (folded|laptop|nothing), setting [A-Za-z]+"
        a=a "|(trackpad|built-in keyboard) asked to turn (on|off)|rotating " n " to " n ")$"
      }
      $1 !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ || $2 !~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9][.][0-9]+$/ {next}
      {
        if (i=index($0,"[org.g8hackintosh.RotomISH:app] ")) {from="app"; text=substr($0,i+32); ok=(text ~ a)}
        else if (i=index($0,"RotomISH: ")) {from="driver"; text=substr($0,i+10); ok=(text ~ k)}
        else next
        if (!ok) {left++; next}
        line=$1 " " $2 " " from " " text; count++
        if (count<=1000) print line; else late[count%4000]=line
      }
      END {
        first=count-3999; if (first<1001) first=1001
        if (first>1001) print "...",first-1001,"lines left out here"
        for (j=first;j<=count;j++) print late[j%4000]
        if (!count) print "No messages. Only the debug builds write them."
        print "Lines not recognised and left out:",left+0
      }'
}
{
  section "System"
  sw_vers -productVersion; sw_vers -buildVersion; uname -m
  section "Loaded drivers"
  kmutil showloaded 2>/dev/null | awk '$6 ~ /\.(RotomISH|TabletSwitch|VoodooI2C|VoodooI2CHID|PS2Keyboard|PS2Controller|Lilu)$/ && $7 ~ /^\([0-9.]+\)$/ {n=split($6,a,"."); print a[n],$7; seen++} END {if (!seen) print "No matching drivers visible"}' || echo "Driver list unavailable"
  for c in RotomISH TabletSwitch RotomLight; do
    section "$c"; ioreg -r -c "$c" -d1 -l -w0 2>/dev/null | registry || echo "Registry unavailable"
  done
  section "Installed companion"
  bundle="$HOME/Applications/RotomISH.app"
  if [ -d "$bundle" ]; then
    id=$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist" 2>/dev/null || true)
    version=$(plutil -extract CFBundleShortVersionString raw "$bundle/Contents/Info.plist" 2>/dev/null || true)
    if [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then echo "Version $version"; fi
    if ! codesign --verify --strict "$bundle" 2>/dev/null; then echo "Signature invalid or unavailable"
    elif [ "$id" = org.g8hackintosh.RotomISH.Companion ]; then
      echo "Signature intact"
      "$bundle/Contents/MacOS/RotomISH" --status 2>/dev/null | app_status || echo "Status unavailable"
    elif [ "$id" = com.g8.RotomISH.Companion ]; then echo "Legacy app, live counters require 0.4.0"
    else echo "Unrecognized app identifier"; fi
  else echo "No app in user Applications"; fi
  section "Message counts, last 15 minutes"
  logs || echo "Log access unavailable, ignore counts"
  if [ -n "$span" ]; then
    section "Debug messages, $([ "$span" = boot ] && echo "since startup" || echo "last 15 minutes")"
    log_lines || echo "Log access unavailable"
  fi
  section "App crash reports on disk"
  shopt -s nullglob
  reports=("$HOME"/Library/Logs/DiagnosticReports/RotomISH-*.ips)
  echo "Count visible to this process: ${#reports[@]}"
} > "$tmp/report"
# Do not overwrite an existing file. Never include the destination in the report.
(set -C; cat "$tmp/report" > "$out")
echo "Saved: $out"
echo "Review the file before sharing. Nothing was uploaded."
