# Third-party software

GlassMusic includes macOS binaries from [FFmpegKit by kingslay](https://github.com/kingslay/FFmpegKit), licensed under GPL-3.0 ([copy](Vendor/FFmpegKit/LICENSE)). Its source and build scripts are in that repository. GlassMusic keeps only the macOS binaries and otherwise leaves them unchanged.

That package bundles these projects, each under its own license:

[FFmpeg](https://ffmpeg.org), [mpv](https://mpv.io), [libass](https://github.com/libass/libass), [libplacebo](https://code.videolan.org/videolan/libplacebo), [dav1d](https://code.videolan.org/videolan/dav1d), [libdovi](https://github.com/quietvoid/dovi_tool), [MoltenVK](https://github.com/KhronosGroup/MoltenVK), [Little CMS](https://www.littlecms.com), [FreeType](https://freetype.org), [FriBidi](https://github.com/fribidi/fribidi), [HarfBuzz](https://harfbuzz.github.io), [Fontconfig](https://www.freedesktop.org/wiki/Software/fontconfig/), [Opus](https://opus-codec.org), [SRT](https://github.com/Haivision/srt), [ZVBI](https://zapping.sourceforge.net/ZVBI/), [OpenSSL](https://www.openssl.org).

## Map data

`Sources/GlassMusic/Resources/globe.json` holds land points made from Natural Earth (public domain), by way of world-atlas (ISC, Michael Bostock), and station locations from the radio-browser.info directory, gathered to the nearest degree.
