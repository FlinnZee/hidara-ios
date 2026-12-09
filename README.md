# hidara for iPhone

hidara, the music player, for iOS. Native SwiftUI, dark only, with Liquid Glass on iOS 26.

## What it does

- Search, Explore, moods and genres, albums, artists and playlists from YouTube Music, with JioSaavn when YouTube won't serve a song.
- Background play, the lock screen, Control Center and AirPlay, crossfade, a sleep timer, and the queue kept between launches.
- Synced lyrics (LRCLIB, SimpMusic, YouTube Music) with translation, romanisation and share cards. Lines never move; only the sung line lights up.
- Sound effects: a 10-band equalizer, bass, drive, reverb, speed, and 8D, with the desktop and Android presets.
- Liked songs, playlists (and Spotify playlist import), saved albums and artists, history, downloads, and music from the Files app.
- Daily, mood and era mixes made on the phone, mixes from your own words, Wrapped, Best Part and moving covers.
- An optional hidara account that keeps everything the same on your phone and PC, and carries on from your other device.
- YouTube Music sign-in for your own Home, likes, playlists and history.
- Last.fm and ListenBrainz scrobbling.
- Friends, live listening, messages and the community. Chat never interrupts the music.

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
