<div align="right">

**English** | [简体中文](README.md)

</div>

<div align="center">

<img src="docs/icon.png" width="140" alt="Melody" />

# Melody

**A third-party NetEase Cloud Music player for iOS, with lyrics matching and LX custom sources**

[![License](https://img.shields.io/github/license/ili098/Melody)](LICENSE)
[![Download](https://img.shields.io/github/v/release/ili098/Melody)](https://github.com/ili098/Melody/releases)
[![Stars](https://img.shields.io/github/stars/ili098/Melody)](https://github.com/ili098/Melody/stargazers)
[![Platform](https://img.shields.io/badge/platform-iOS%2018%2B-blue?logo=apple)](#install)

[Download IPA](https://github.com/ili098/Melody/releases/latest) · [Issues](https://github.com/ili098/Melody/issues) · [Releases](https://github.com/ili098/Melody/releases)

Forked from [missuo/kumone](https://github.com/missuo/kumone).

</div>

> Melody is an unofficial open-source project, not affiliated with NetEase Cloud Music or its affiliates. Updates are irregular, and APIs and features may break as the service changes.

## Screenshots

### Main pages

<p align="center">
  <img src="docs/screenshots/home.jpg" alt="Home" width="24%">
  <img src="docs/screenshots/daily.jpg" alt="Daily recommendations" width="24%">
  <img src="docs/screenshots/lyrics-page.jpg" alt="Lyrics page" width="24%">
  <img src="docs/screenshots/queue.jpg" alt="Play queue" width="24%">
</p>

<p align="center">Home · Daily recommendations · Lyrics page · Play queue</p>

## Lyrics

**Lyrics matching**　When NetEase only has line-level lyrics, Melody searches QQ Music and Kugou for the same track, verifies the version, and swaps in word-timed lyrics. AMLL TTML and Apple Music lyrics are also supported; Apple Music lyrics are a plugin extension and are not provided by this project. If the winning lyrics have no translation, one is merged in from another platform automatically.

**Metal lyrics and playback controls**　Lyrics rendering and playback controls come from [MelismaKit](https://github.com/kmgcc/melismakit): word-timed sync with translation on the same screen, tap a line to seek. In immersive lyrics mode, five seconds without a touch hides the controls and lets the lyrics fill the screen; tap to bring them back.

<p align="center">
  <a href="docs/showcase/lyrics.mp4"><img src="docs/showcase/lyrics.gif" width="320" alt="Word-timed lyrics in action"></a>
</p>

<p align="center">Word-timed lyrics in action</p>

<details>
<summary>Apple Music lyrics entry</summary>

Apple Music lyrics are a plugin extension under Settings → Lyrics Matching and require your own third-party plugin file and key. This project does not provide the plugin or any key.

</details>

## Playback and sources

**LX custom sources**　A resident LX source engine with file-based script import. Imported sources are tried first for playback links, falling back to the official route when they fail, with automatic source switching and update checks.

**AutoMix**　Added by this fork with reference to upstream Kumone, including mixing rules and mix settings for beat-matched transitions.

**Immersive player**　Adapted from the upstream player interface, with an artwork-tinted background, large artwork and large synced lyrics, with a flowing-light background and beat vignette ported from MeloX. Animated artwork plays along with the music; one player style, kept simple.

<p align="center">
  <a href="docs/showcase/artwork-1.mp4"><img src="docs/showcase/artwork-1.gif" width="240" alt="Animated artwork demo 1"></a>
  <a href="docs/showcase/artwork-2.mp4"><img src="docs/showcase/artwork-2.gif" width="240" alt="Animated artwork demo 2"></a>
  <a href="docs/showcase/artwork-3.mp4"><img src="docs/showcase/artwork-3.gif" width="240" alt="Animated artwork demo 3"></a>
</p>

<p align="center">Animated artwork in action</p>

<details>
<summary>Quality and grayed-out tracks</summary>

Quality from standard to Hi-Res, with shuffle, repeat and up-next queue. Grayed-out tracks can play through common unblock sources.

</details>

## Discovery and library

**Home and browse**　Daily recommendations, personal roaming, heartbeat mode, recommended and radar playlists, charts, new albums and categorized playlists.

**Search**　All, songs, artists, albums and playlists, with a search page redesigned in this fork.

**Library**　Liked songs, playlists, saved albums, followed artists, recent plays and cloud drive. QR-code login, kept locally.

**Bottom bar**　Choose which tabs the bottom bar shows and keep only what you need; tab labels can be turned off for an icon-only bar, and a bottom edge blur fades content softly as it scrolls underneath.

## Features

- Daily recommendations, personal roaming, heartbeat mode and radar playlists
- Recommended and categorized playlists, charts, new albums and artists
- Search across all, songs, artists, albums and playlists
- Liked songs, playlists, saved albums, followed artists, recent plays and cloud drive
- QR-code login kept locally, iCloud sync for settings and playback handoff

- LX custom sources with automatic switching and update checks
- Quality from standard to Hi-Res, grayed-out track unblocking and song cache
- Next-track preload, autoplay on launch and sound-effect presets
- AutoMix smart mixing, automatic transitions, loudness compensation, mixing rules and settings

- Lyrics matching, merged platform translations and an Apple TTML lyrics entry
- Metal word-timed lyrics with translation, Japanese romaji and kanji readings
- Immersive full-screen lyrics and tap-to-seek
- Animated artwork, flowing-light background, beat vignette and artwork-gradient background
- Immersive and vinyl player modes, landscape player styles
- Main-window ambient color, dark / light themes and a VIP badge toggle
- Customizable bottom bar, optional tab labels and bottom edge blur

## Differences from upstream

- Lyrics matching (including merged platform translations) and LX custom sources added
- MelismaKit Metal lyrics and playback controls integrated
- AutoMix smart mixing added by this fork (with reference to upstream), including mixing rules and mix settings
- Search UI redesigned; five player styles reduced to one
- Customizable bottom bar, optional tab labels and bottom edge blur
- Animated artwork

## Install

Requires **iOS 18 or later**. Each release ships an **unsigned** `Melody-iOS-x.y.z.ipa`; sign it with your own Apple ID using [AltStore](https://altstore.io), [SideStore](https://sidestore.io), [Sideloadly](https://sideloadly.io) or Xcode.

AltStore / SideStore source for automatic updates:

```text
https://github.com/ili098/Melody/releases/latest/download/altstore.json
```

<details>
<summary>Updating</summary>

Check for updates in Settings to get the new build, then reinstall with the same tool; login state and settings are kept. TrollStore devices can update in-app.

</details>

## Feedback

Report issues on [GitHub Issues](https://github.com/ili098/Melody/issues) with your device model, iOS version, Melody version and steps to reproduce. Updates are irregular; please do not rush releases.

## Build from source

Requires macOS and Xcode 26+.

```bash
xcodebuild -workspace ios/KumoneIOS.xcworkspace -scheme KumoneIOS \
  -configuration Release -destination 'generic/platform=iOS' build
```

## Notes

- iOS only; no macOS build
- NetEase Cloud Music only for now; other platforms may be considered later

## Credits

- [missuo/kumone](https://github.com/missuo/kumone) (LGPL-3.0-only) — the upstream project; the basic interface and playback come from upstream, and the immersive mode is adapted from the upstream player interface
- [MelismaKit](https://github.com/kmgcc/melismakit) (AGPL-3.0-only, derived from AMLL) — Metal lyrics and playback controls
- [MeloX](https://github.com/youshen2/MeloX) (GPL-3.0) — flowing-light background and beat vignette
- [LX Music](https://github.com/lyswhut/lx-music-mobile) (Apache-2.0) — LX custom-source specification and script environment

## Disclaimer and license

- Melody is an unofficial open-source project, not affiliated with NetEase Cloud Music or its affiliates. APIs and features may break as the service changes.
- This project is developed for learning and research and is for personal use only. Melody adds no extra restrictions to the AGPL-3.0-covered code; third-party code, resources and models remain under their own licenses, see the source notices below.
- This project does not host, reproduce or distribute any music content and runs no server. LX custom sources are imported by the user, who is responsible for those scripts and the links they produce.
- Users must comply with local laws, the NetEase Cloud Music terms of service and music copyright requirements. Music data and copyrights belong to their respective owners and platforms.
- The project is provided without warranty as stated in the license; use is at your own risk.
- Upstream Kumone is LGPL-3.0-only ([LICENSES/LGPL-3.0-only.txt](LICENSES/LGPL-3.0-only.txt) + [COPYING](COPYING)), the vendored MelismaKit is AGPL-3.0-only and the MeloX flowing-light background is GPL-3.0, so **Melody as a whole is distributed under AGPL-3.0-only** (root [LICENSE](LICENSE)). Distributing a build requires making the corresponding source available.

<details>
<summary>Third-party licenses and source notices</summary>

- [NOTICE](NOTICE) — license stack and provenance
- [Vendor/melismakit-ios/LICENSE](Vendor/melismakit-ios/LICENSE) and [Vendor/melismakit-ios/NOTICE](Vendor/melismakit-ios/NOTICE) — MelismaKit license and attribution, preserved as-is

</details>
