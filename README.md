# hidara for iPhone

hidara, the music player, for iOS. Native SwiftUI, dark only, with Liquid Glass on iOS 26.

## What it does

- Search and play songs, albums, artists and playlists from YouTube Music.
- Plays in the background, from the lock screen and Control Center, and over AirPlay.
- Falls back to JioSaavn when YouTube won't serve a song.
- Synced lyrics (LRCLIB, SimpMusic, YouTube Music).
- Liked songs, your own playlists, saved albums and artists, history.
- An optional hidara account that keeps all of that the same on your phone and PC.

## Building

There's no Xcode project in the repo: `project.yml` describes it and [XcodeGen](https://github.com/yonaskolb/XcodeGen) makes it.

```sh
brew install xcodegen
xcodegen generate
open hidara.xcodeproj
```

Every push builds on GitHub Actions (`.github/workflows/build.yml`): an unsigned `hidara.ipa`, plus screenshots from an iPhone simulator. To capture particular screens:

```sh
gh workflow run build.yml -f screens="home search nowplaying lyrics"
```

Screens: `home`, `search`, `nowplaying`, `lyrics`, `queue`, `album`, `artist`, `library`, `liked`, `settings`, `mini` (see `App/Sources/App/DemoRoute.swift`).

## Installing

The IPA is unsigned. Install it with SideStore, AltStore or Sideloadly and a free Apple ID; it then runs for 7 days between refreshes. Push notifications and CarPlay aren't available to sideloaded apps.

## Contact

tnduenox@gmail.com
