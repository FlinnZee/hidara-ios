#!/usr/bin/env bash
# Launch the app on the booted simulator once per screen and take a screenshot of each.
# The app reads -screen <name> (see App/Sources/App/DemoRoute.swift) and opens that screen.
set -u
UDID="$1"
SCREENS="${2:-}"
[ -z "$SCREENS" ] && SCREENS="home search nowplaying lyrics queue album artist library home settings"
BUNDLE=com.nimaa.hidara
mkdir -p shots
i=1
for s in $SCREENS; do
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" com.apple.Preferences >/dev/null 2>&1 || true
  # lyricsmotion: the lyrics screen, shot several times a second apart, to see the lines move
  target="$s"; [ "$s" = "lyricsmotion" ] && target=lyrics
  xcrun simctl launch "$UDID" "$BUNDLE" -screen "$target" || true
  # Network-backed screens need time to load (search, playback, lyrics).
  case "$s" in
    home|settings|library|teaser|friends|chat|channel|announce|community|person|jams|ranks|wrapped) sleep 10 ;;
    milestone) sleep 7 ;;
    jam|jamhost) sleep 24 ;;
    lyrics|lyricsmotion) sleep 34 ;;
    nowplaying|queue|sound|soundoff|eightd|downloads) sleep 26 ;;
    mixes) sleep 60 ;;
    *) sleep 16 ;;
  esac
  # Background first, so the app saves the listen in progress before it's closed
  xcrun simctl io "$UDID" screenshot "shots/$(printf '%02d' $i)-$s.png" || true
  if [ "$s" = "lyricsmotion" ]; then
    for k in 1 2 3 4 5 6; do
      sleep 1.5
      xcrun simctl io "$UDID" screenshot "shots/$(printf '%02d' $i)-$s-$k.png" || true
    done
  fi
  xcrun simctl launch "$UDID" com.apple.Preferences >/dev/null 2>&1 || true
  sleep 2
  i=$((i+1))
done
DATA=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data 2>/dev/null)
cp "$DATA/Documents/hidara-log.txt" shots/app-log.txt 2>/dev/null || echo "no app log" > shots/app-log.txt
ls -la shots
