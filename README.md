<p align="center"><img src="Xcode/AppIcon-preview.png" width="160" alt="GlassMusic icon: a record sliding out of a glass sleeve"></p>

# GlassMusic

A music player for macOS 26 that brings Apple Music, YouTube Music, world radio and your own files into one app, built with SwiftUI and Liquid Glass.

- **One search.** Every source answers at once. A song found on several services is shown once.
- **One queue.** An Apple Music song can be followed by a YouTube song or a file on your Mac.
- **One library.** Playlists, albums, artists and songs together, with a filter for each source.
- **The record behind the glass.** The window takes its color and backdrop from the artwork that's playing.
- **Lyrics.** Synced, with translation and romanization. The timeline is thicker where the song is sung.
- **And more:** listening stats, smart playlists, a 10-band equalizer, a mini player, a notch player, a widget, Listen Together rooms, and scrobbling to ListenBrainz and Last.fm.

## Requirements

- macOS 26 on a Mac with Apple silicon
- For Apple Music: an Apple Music subscription
- For your YouTube Music playlists and likes: a Google account. Playing works without one.

## Install

Download the DMG from this repository's Releases page and drag GlassMusic to Applications.

Releases are not notarized by Apple, so macOS blocks the first launch. Open GlassMusic once, then go to System Settings, Privacy & Security, and choose **Open Anyway**.

If Apple Music stays empty, open Apple's Music app once and accept its privacy notice.

## Build

You need Xcode 26 or later.

```bash
swift test
```

```bash
./Scripts/build-app.sh desktop
```

```bash
open .build/app/GlassMusic.app
```

This build is signed for your Mac only. Everything works in it except Apple Music.

### With Apple Music

Apple only gives music access to apps signed by a developer team, so you need an Apple Developer Program membership.

1. In `project.yml`, set `DEVELOPMENT_TEAM` to your team ID and change the bundle IDs and app group to your own.
2. In the Apple Developer portal, turn on the MusicKit service for your app ID.
3. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen), run `xcodegen generate`, and run the **GlassMusic** scheme in Xcode.

`Scripts/make-dmg.sh` makes a signed DMG. It needs a Developer ID certificate, and your team ID in place of the one in the script.

## What goes over the network

GlassMusic has no server and no analytics. It talks to:

| Service | When | What it gets |
|---|---|---|
| Apple Music | After you connect it | Requests made through Apple's MusicKit |
| YouTube Music | Home, search and playback | Searches and playback, plus your session if you sign in |
| [radio-browser.info](https://www.radio-browser.info) and radio stations | Radio and search | Your station searches |
| [LRCLIB](https://lrclib.net) | When a song plays | Title, artist, album and length |
| Google Translate | Only if you turn on translation or romanization | Lyrics text |
| ListenBrainz, Last.fm | Only if you turn them on | What you play |
| Listen Together server | Only in a room | The name you enter and what's playing. The default server is run by a third party, and you can use your own. |

Sign-in sessions stay on your Mac. Scrobbling tokens are kept in the Keychain.

## Please note

GlassMusic is an independent project. It is not made, endorsed or supported by Apple, Google or YouTube, and their names are trademarks of their owners.

YouTube Music has no public API for players. GlassMusic uses its website and private endpoints, which can stop working at any time and may go against YouTube's terms. Whether to use it is up to you.

## Contributing

Read [DESIGN.md](DESIGN.md) before changing a screen and [ARCHITECTURE.md](ARCHITECTURE.md) for how the code fits together. Run `swift test` before opening a pull request.

## License

GPL-3.0. See [LICENSE](LICENSE). GlassMusic includes FFmpeg and other libraries, listed in [THIRD-PARTY.md](THIRD-PARTY.md).

`privacy.html` and `support.html` were written for an earlier App Store edition, which was never released. The table above describes this one.
