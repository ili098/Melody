<div align="right">

**English** | [简体中文](README_CN.md)

</div>

<div align="center">

<img src="docs/icon.png" width="140" alt="Melody" />

# Melody

**A third-party NetEase Cloud Music player for iPhone and iPad, built with native SwiftUI**

[![Platform](https://img.shields.io/badge/platform-iOS%2018%2B-blue?logo=apple)](#building)
[![Swift](https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white)](Package.swift)
[![License](https://img.shields.io/badge/license-AGPL--3.0--only-orange)](NOTICE)

Forked from [missuo/kumone](https://github.com/missuo/kumone).

</div>

> Melody is an unofficial open-source project, not affiliated with NetEase Cloud Music or its affiliates. APIs and features may break as the NetEase service changes.

## Differences from upstream

- **Lyrics matching** — multi-platform word-synced lyrics matching (NetEase / QQ / Kugou / Apple TTML), including merged platform translation
- **LX custom sources** — resident LX source engine with script-file import; imported sources are tried first, falling back to the official stream, with automatic source switching and update checks
- **Metal lyrics** — iOS lyrics rendering uses the [MelismaKit](https://github.com/kmgcc/melismakit) Metal component; the legacy lyrics component has been removed
- **AutoMix** — mixing rules and mix settings
- **Search UI** — redesigned search page layout and interactions
- **Player style** — the original five player styles are reduced to one
- Downloaded-songs entries and the fluid artwork background option are temporarily hidden (code kept, restorable)
- Apple Music lyrics are an optional entry point requiring your own third-party plugin file and key; neither is bundled in this repository

## Features

- 🔐 **QR code login** — scan with the official app; cookies persisted locally and auto-refreshed
- 🏠 **Home** — daily recommendations, Personal FM, Heartbeat Mode, recommended playlists, radar playlists, charts, new albums, recommended artists
- 🧭 **Explore** — category playlists with infinite scrolling
- 🎵 **Playback** — AVPlayer engine, Standard to Hi-Res quality, shuffle / repeat / play-next queue
- 🔓 **Gray track unblocking** — native implementation of the common unblock sources
- 🖼 **Immersive now-playing page** — artwork-tinted backdrop, large artwork, big synced lyrics
- 📝 **Lyrics** — word-synced lyrics with translation, click to seek
- 📚 **Library** — liked songs, playlists, saved albums, followed artists, recently played, cloud disk
- 🔍 **Search** — aggregate / songs / artists / albums / playlists
- 🌐 **Localization** — English and Simplified Chinese, following the system language

## Installation

Every release ships an **unsigned** `Melody-iOS-x.y.z.ipa` (iOS 18+). Install it with a sideloading tool that signs the IPA with your own Apple ID — [AltStore](https://altstore.io), [SideStore](https://sidestore.io), [Sideloadly](https://sideloadly.io) or Xcode.

Updating: Settings → About → **Check for Updates** links to the new release; reinstall with the same tool and your sign-in state and settings are kept. AltStore / SideStore can track releases via <https://github.com/ili098/Melody/releases/latest/download/altstore.json>. On TrollStore devices the update installs in-app with one tap.

## Building

Requires macOS and Xcode 26+.

```bash
xcodebuild -workspace ios/KumoneIOS.xcworkspace -scheme KumoneIOS \
  -configuration Release -destination 'generic/platform=iOS' build
```

## Notes

- Updates are irregular; no maintenance schedule is promised
- iOS only, no macOS version; no CarPlay
- NetEase only; no other platforms will be added

## Credits

- [missuo/kumone](https://github.com/missuo/kumone) (LGPL-3.0-only) — the upstream project
- [MelismaKit](https://github.com/kmgcc/melismakit) (AGPL-3.0-only, derived from AMLL) — iOS Metal lyrics component; its LICENSE and NOTICE are preserved in `Vendor/melismakit-ios/`
- [YesPlayMusic](https://github.com/qier222/YesPlayMusic) (MIT, © qier222) — feature design reference
- [kaset](https://github.com/sozercan/kaset) (MIT, © sozercan) — UI design system reference
- The open-source gray-track unblock server project (LGPL-3.0-only) — source matching reference
- [LyricsX](https://github.com/ddddxxx/LyricsX) (MPL-2.0, © ddddxxx) — lyrics window design reference

## License

See [NOTICE](NOTICE) for the license stack: upstream Kumone is LGPL-3.0-only ([LICENSE](LICENSE) + [COPYING](COPYING)) and the vendored MelismaKit is AGPL-3.0-only, so **Melody as a whole is distributed under AGPL-3.0-only**. Distributing a build requires making the corresponding source available.

For learning and personal use only — all music data and rights belong to their respective owners and source platforms.
