# How GlassMusic fits together

Swift 6, SwiftUI, macOS 26. `Package.swift` builds and tests it. `project.yml` generates the Xcode project, which is needed for signing, Apple Music and the widget's app group.

## The idea

Every ID says where a thing plays from: `applemusic://`, `local://`, `radio://`, and anything else is YouTube Music (`Models/MusicSource.swift`). Services map their data to the shared `Song`, `Album`, `Playlist` and `Artist`, so pages and the queue never need to know which service they are showing.

## Playback

`PlayerService` owns the one queue. `start(_:)` looks at a song's source and hands it to an engine:

| Source | Engine |
|---|---|
| Apple Music | `AppleMusicPlayback`, MusicKit's `ApplicationMusicPlayer`, one song at a time |
| YouTube Music | `PlayerWebView`, a hidden web view on music.youtube.com |
| Files | `LocalPlayer`, AVAudioEngine, with FFmpeg for formats macOS can't read |
| Radio | `RadioStreamPlayer`, AVPlayer |

When a song ends the engine tells `PlayerService`, which starts the next one. Apple Music doesn't announce endings, so `AppleMusicPlayback.watch` checks twice a second. The equalizer and speed don't reach Apple Music, because its audio is protected.

## Where things are

```
Sources/GlassMusic/
  Design/        Ink (color from artwork), Backdrop (artwork scene, glass), Sleeve, Controls
  Models/        MusicModels, MusicSource, LocalAudioModels, SmartPlaylist, NavigationItem
  Services/
    MusicCatalog.swift   opens any album, playlist or artist
    AppleMusic/  API/ (YouTube Music)  LocalAudio/  Radio/  Lyrics/  ListenTogether/
    Player/      PlayerService, engines, equalizer, Now Playing, scrobbling, widget state
  Views/         MainWindow, Rail, Player/, Pages/, Components/, Notch/
Sources/GlassMusicWidget/   the desktop widget
Tests/                      swift test
Vendor/FFmpegKit/           macOS binaries, see THIRD-PARTY.md
```

## Notes

- `GLASSMUSIC_APP_STORE=1` compiles an edition without YouTube Music and FFmpeg. It isn't released.
- Settings are in UserDefaults under `glassmusic.`; tokens are in the Keychain.
- Tests that use the network are off by default. Turn them on with `GLASSMUSIC_LIVE_METADATA=1` or `GLASSMUSIC_LIVE_ROOM=1`.
