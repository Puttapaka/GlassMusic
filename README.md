<p align="center">
  <img src="docs/icon.png" width="132" alt="GlassMusic icon: a record sliding out of a glass sleeve">
</p>

<h1 align="center">GlassMusic</h1>

<p align="center">
  Apple Music, YouTube Music, world radio and your own files.<br>
  One Mac app, one search, one queue.
</p>

<p align="center">
  <a href="https://github.com/Puttapaka/GlassMusic/releases"><img src="docs/download.svg" height="48" alt="Download for Mac"></a>
</p>

<p align="center">
  Free and open source. Needs macOS 26 and Apple silicon.
</p>

<p align="center">
  <img src="docs/radio.webp" alt="The Radio page: a dotted globe with the United States lit up by its radio stations, station covers below it, and the player on the right">
</p>

## Everything plays together

Your music is spread over several services. GlassMusic puts it back in one place, so an Apple Music song can be followed by a YouTube song, then a FLAC from your own disk.

- **One search.** Every source answers at once, and a song found on several of them is shown once.
- **One queue.** Mix songs from Apple Music, YouTube Music and your files in any order.
- **One library.** Playlists, albums, artists and songs side by side, with a filter for each source.

## The record behind the glass

The artwork that's playing melts into the window, and the controls float over it on Liquid Glass tinted to match. Open the full player and the cover takes over.

<p align="center">
  <img src="docs/player.webp" alt="The full player: album artwork fills the window, with the queue and the playback controls on dark glass">
</p>

Lyrics scroll in time with the song, with translation and romanization if you want them. The timeline is thicker where the song is sung, so you can see the breaks.

## Places to dig

Search starts with faces of the artists you play, and a crate for every genre with a top album sticking out.

<p align="center">
  <img src="docs/search.webp" alt="The Search page: round artist photos, and a grid of colored genre crates with album covers">
</p>

| Also inside | |
|---|---|
| **Radio** | Turn the globe, click a light, and hear what's on there. Or spin it and see where you land. |
| **Stats** | Your artists as a wall of photos, your day drawn as a record, and a picture to share. |
| **Listen Together** | Start a room and friends hear the same second of the song. Rooms play YouTube Music songs. |
| **Your files** | FLAC, ALAC, WAV, MP3, AAC, Ogg, Opus and DSD, with smart playlists. |
| **Sound** | A 10-band equalizer, playback speed and a sleep timer. |
| **On your Mac** | A mini player, a menu bar player, a player in the notch, and a widget. |
| **Scrobbling** | ListenBrainz and Last.fm. |

## Install

1. Download the DMG from the [Releases page](https://github.com/Puttapaka/GlassMusic/releases) and drag GlassMusic to Applications.
2. Open it. macOS blocks the first launch, because releases are signed but not notarized by Apple.
3. Go to **System Settings › Privacy & Security** and choose **Open Anyway**.

**What you need for each source**

| Source | You need |
|---|---|
| Apple Music | A subscription. If it stays empty, open Apple's Music app once and accept its privacy notice. |
| YouTube Music | Nothing to play songs. A Google account for your playlists and likes. |
| Radio and your files | Nothing |

> [!NOTE]
> YouTube Music has no public API for players. GlassMusic uses its website and private endpoints, which can stop working at any time and may go against YouTube's terms. Whether to use it is up to you.

<details>
<summary><b>Keyboard shortcuts</b></summary>
<br>

| Keys | What they do |
|---|---|
| <kbd>Space</kbd> | Play or pause |
| <kbd>⌘</kbd> <kbd>←</kbd> / <kbd>→</kbd> | Previous or next song |
| <kbd>⌘</kbd> <kbd>↑</kbd> / <kbd>↓</kbd> | Volume |
| <kbd>⌘</kbd> <kbd>F</kbd> | Search |
| <kbd>⌘</kbd> <kbd>L</kbd> | Like the song |
| <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>R</kbd> | Start radio from the song |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>S</kbd> | Shuffle |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>R</kbd> | Repeat |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>M</kbd> | Mini player |

Volume keys don't affect Apple Music, which follows your Mac's own volume.

</details>

## What goes over the network

GlassMusic has no server and no analytics. Sign-in sessions stay on your Mac, and scrobbling tokens are kept in the Keychain. It talks to:

| Service | When | What it gets |
|---|---|---|
| Apple Music | After you connect it | Requests made through Apple's MusicKit |
| YouTube Music | Home, search and playback | Searches and playback, plus your session if you sign in |
| [radio-browser.info](https://www.radio-browser.info) and radio stations | Radio and search | Your station searches |
| [LRCLIB](https://lrclib.net) | When a song plays | Title, artist, album and length |
| Google Translate | Only if you turn on translation or romanization | Lyrics text |
| ListenBrainz, Last.fm | Only if you turn them on | What you play |
| Listen Together server | Only in a room | The name you enter and what's playing. The default server is run by a third party, and you can use your own. |

## Build it yourself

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

<details>
<summary><b>Building with Apple Music</b></summary>
<br>

Apple only gives music access to apps signed by a developer team, so you need an Apple Developer Program membership.

1. In `project.yml`, set `DEVELOPMENT_TEAM` to your team ID and change the bundle IDs and app group to your own.
2. In the Apple Developer portal, turn on the MusicKit service for your app ID.
3. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen), run `xcodegen generate`, and run the **GlassMusic** scheme in Xcode.

`Scripts/make-dmg.sh` makes a signed DMG. It needs a Developer ID certificate, and your team ID in place of the one in the script.

</details>

## Contributing

Read [DESIGN.md](DESIGN.md) before changing a screen, and [ARCHITECTURE.md](ARCHITECTURE.md) for how the code fits together. Run `swift test` before opening a pull request.

## License

GPL-3.0, see [LICENSE](LICENSE). GlassMusic includes FFmpeg and other libraries, listed in [THIRD-PARTY.md](THIRD-PARTY.md).

GlassMusic is an independent project. It is not made, endorsed or supported by Apple, Google or YouTube, and their names are trademarks of their owners. Artwork in the screenshots belongs to its owners.

<sub>`privacy.html` and `support.html` were written for an earlier App Store edition, which was never released. The network table above describes this one.</sub>
