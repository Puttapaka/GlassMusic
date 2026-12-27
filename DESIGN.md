# GlassMusic design

**The record behind the glass.** The sleeve you're playing melts into the window's backdrop. Everything you touch floats over it on Liquid Glass that holds the record's colour.

## Rules
1. **Places, not services.** Search, Home, New, Library, Radio. Each mixes every connected source; `SourceMark` says where a thing plays from, and tabs filter by source. Never add a page for one service.
2. **The backdrop is the artwork.** `ArtScene` (`Design/Backdrop.swift`) keeps its hues and layout and squeezes lightness into a narrow band, so text reads on any sleeve. A test checks every colour it can produce. Record pages wear their own artwork.
3. **Glass floats, and never sits on glass.** `panelGlass` for the rail, player, search field, messages. `floatingGlass` for single controls over the page or artwork. Inside a panel `\.isOnGlass` is true and buttons, tabs and fields turn flat by themselves.
4. **Covers slide under the glass, words don't.** Pages fill the window; `\.shell` is how far the panels reach over them. `EdgeScroll` for covers, `TabScroll` or a fade for text. Covers fade out just inside the edge of a panel, so nothing shines through its controls. Glass over sharp artwork uses `panelGlass(isOverArtwork: true)`.
5. **Corners share a centre.** Panel 24, gap 10, sleeve inside it 14. Covers 10. Artists are circles.
6. **Ink from the record.** `Ink` mixes one hue in fixed OKLCH steps. No system blue. `field` is only for the recap and widget.
7. **Type does the hierarchy.** `.display(_:)` (SF Compressed Heavy) for names, titles, figures. No all caps labels, no eyebrows.
8. **Nothing fake.** The timeline is thick where the synced lyrics are sung. No invented waveforms.
9. **Stats show the music.** Artists are photos sized by rank, hours are grooves on a record, songs are sleeves. One hue per chart, the current mark highlighted, a sentence above it that follows the pointer.
10. **Radio is a place, a room is a table.** The globe's lights are real station locations, and its day side is where it is day now. Stations show their logo, or a sleeve printed from their name or frequency (`Print`). In Listen Together people sit round the record, you nearest.
11. **Search starts with something to look at.** Before typing: recent searches, your artists as faces, genre crates with their number one album sticking out. After: the best match as a picture with songs beside it.
12. **Motion answers an action.** Respect Reduce Motion, and the Frosted / Clear / Solid choice in Settings.

## Icon
`Xcode/AppIcon.icon` (open in Icon Composer): a record sliding out of a frosted glass sleeve. Light, dark and tinted.

## Sizes
The window can be as small as 960 × 620. `\.pageWidth` is the room between the panels; never measure a page from its own contents. Large names use `displaySize(_:fitting:)` so no word is split.
