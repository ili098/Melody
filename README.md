> [!IMPORTANT]
> This repository has no affiliation with NetEase Cloud Music, and contains none of its domains or API addresses.

<div align="right">

**English** | [简体中文](README_CN.md)

</div>

<div align="center">

<img src="docs/icon.png" width="140" alt="Melody" />

# Melody

**A native music player for macOS and iOS**

Built with SwiftUI · No third-party server · Sparkle auto-updates

[![Platform](https://img.shields.io/badge/platform-macOS%2015%2B%20%7C%20iOS%2018%2B-blue?logo=apple)](#building)
[![Swift](https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white)](Package.swift)
[![License](https://img.shields.io/badge/license-AGPL--3.0--only-orange)](NOTICE)

</div>

## About this project

**Melody** is an unofficial fork of [missuo/kumone](https://github.com/missuo/kumone),
modified by **Well**. The upstream Kumone feature set and design are kept;
the changes below are what this fork adds or adjusts.

### Changes in this fork

- **Lyrics matching** — multi-platform word-synced lyrics matching
  (NetEase / QQ / Kugou / Apple TTML), including merged platform translation:
  when the winning lyrics have no translation, it is filled in from another platform
- **LX custom sources** — a resident LX source engine with script-file import;
  imported sources are tried first, falling back to the official stream when
  they cannot play; automatic source switching and update checks included
- **Metal lyrics** — iOS lyrics rendering uses the
  [MelismaKit](https://github.com/kmgcc/melismakit) Metal component
  (vendored upstream 1.3.0; the only source change widens the tap highlight
  pill by 12pt on each side, marked with a `Melody:` comment);
  the legacy lyrics component has been removed
- **AutoMix** — mixing rules and mix settings (crossfade / stem transitions)
- **Search UI** — this fork's search page layout and interactions
- **One player style** — the original five player styles are reduced to one
- **Temporarily hidden** — the downloaded-songs entries and the fluid artwork
  background option are removed from the UI for now (code kept, restorable)

Apple Music lyrics are an optional entry point: bring your own third-party
plugin file and key, import it, and enable it under lyrics matching. This
repository does **not** bundle that plugin or any key.

### Boundaries

- Updates are irregular; no maintenance schedule is promised
- No CarPlay
- NetEase only; no other platforms will be added

## Features

- 🔐 **QR code login** — scan with the official app; cookies persisted locally and auto-refreshed
- 🏠 **Home** — daily recommendations, Personal FM, Heartbeat Mode, recommended playlists, radar playlists, charts, new albums, recommended artists
- 🧭 **Explore** — category playlists (curated / official / charts / mood) with infinite scrolling
- 🎵 **Playback** — AVPlayer engine, Standard to Hi-Res quality (lossless with VIP, automatic fallback), shuffle / repeat, play-next queue, gray track detection
- 🔓 **Gray track unblocking** — native implementation of the common unblock sources (pyncmd / Kuwo / Kugou)
- 🖼 **Immersive now-playing page** — artwork-tinted backdrop, large artwork, big synced lyrics
- 📻 **Personal FM** — immersive roaming page with trash / skip
- 📝 **Lyrics** — word-synced lyrics with translation, click to seek
- 🪟 **Desktop lyrics** (macOS) — floating always-on-top lyric line with translation
- 📚 **Library** — liked songs, created / subscribed playlists, saved albums, followed artists, recently played, cloud disk
- 🔍 **Search** — aggregate / songs / artists / albums / playlists
- ☁️ **iCloud Sync** — playback handoff, preferences and sign-in sync across devices (see [documentation](docs/icloud-sync/icloud-sync.md))
- 🌐 **Localization** — English and Simplified Chinese, following the system language

## Installation

### macOS

Requires macOS 15+ (Universal: Apple Silicon and Intel).

Download the latest `Melody-x.y.z.zip` from
[Releases](https://github.com/ili098/kumone/releases/latest), unzip, and drag
it into Applications. Sparkle automatic updates are built in
(menu bar: Melody → Check for Updates…).

### iOS / iPadOS (sideload)

Every release ships an **unsigned** `Melody-iOS-x.y.z.ipa` (iOS 18+). Melody
is an unofficial client and will not be on the App Store, so install it with
a sideloading tool that signs the IPA with your own Apple ID —
[AltStore](https://altstore.io), [SideStore](https://sidestore.io),
[Sideloadly](https://sideloadly.io) or Xcode all work.

Updating: Settings → About → **Check for Updates** links to the new release;
download the IPA and reinstall with the same tool — sign-in state and
settings are kept. AltStore / SideStore can track releases automatically via
<https://github.com/ili098/kumone/releases/latest/download/altstore.json>.

On TrollStore devices the update installs in-app with one tap; plain
sideloads open the download page for a manual reinstall.

## Building

Requires macOS 15+ and Xcode 26+.

```bash
swift build                    # compile
Scripts/build-app.sh           # package the .app (outputs .build/app/Melody.app)
Scripts/compile_and_run.sh     # kill → repackage → relaunch
```

## Credits

- [missuo/kumone](https://github.com/missuo/kumone) (LGPL-3.0-only) — the upstream project
- [MelismaKit](https://github.com/kmgcc/melismakit) (AGPL-3.0-only, derived from AMLL) —
  iOS Metal lyrics component; its LICENSE and NOTICE are preserved in `Vendor/melismakit-ios/`
- [YesPlayMusic](https://github.com/qier222/YesPlayMusic) (MIT, © qier222) — feature design reference
- [kaset](https://github.com/sozercan/kaset) (MIT, © sozercan) — UI design system reference
- The open-source gray-track unblock server project (LGPL-3.0-only) — source matching reference
- [LyricsX](https://github.com/ddddxxx/LyricsX) (MPL-2.0, © ddddxxx) — desktop lyrics window design reference

## License

See [NOTICE](NOTICE) for the license stack: upstream Kumone is LGPL-3.0-only
([LICENSE](LICENSE) + [COPYING](COPYING)) and the vendored MelismaKit is
AGPL-3.0-only, so **Melody as a whole is distributed under AGPL-3.0-only**.
Distributing a build requires making the corresponding source available.

For learning and personal use only — all music data and rights belong to
their respective owners and source platforms.
