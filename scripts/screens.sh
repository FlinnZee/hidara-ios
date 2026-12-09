#!/usr/bin/env bash
# Launch the app on the booted simulator once per screen and take a screenshot of each.
# The app reads -screen <name> (see App/Sources/App/DemoRoute.swift) and opens that screen.
set -u
UDID="$1"
SCREENS="${2:-}"
[ -z "$SCREENS" ] && SCREENS="home"
BUNDLE=com.nimaa.hidara
mkdir -p shots
i=1
for s in $SCREENS; do
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE" -screen "$s" || true
  # Network-backed screens need time to load (search, playback, lyrics).
  case "$s" in
    home|settings|library) sleep 8 ;;
    *) sleep 20 ;;
  esac
  xcrun simctl io "$UDID" screenshot "shots/$(printf '%02d' $i)-$s.png" || true
  i=$((i+1))
done
xcrun simctl spawn "$UDID" log show --last 10m --style compact --predicate 'subsystem == "com.nimaa.hidara"' > shots/app-log.txt 2>&1 || true
ls -la shots
