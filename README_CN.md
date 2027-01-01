<div align="right">

[English](README.md) | **简体中文**

</div>

<div align="center">

<img src="docs/icon.png" width="140" alt="Melody" />

# Melody

**面向 iPhone 与 iPad，使用原生 SwiftUI 构建的第三方网易云音乐播放器**

[![Platform](https://img.shields.io/badge/platform-iOS%2018%2B-blue?logo=apple)](#构建)
[![Swift](https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white)](Package.swift)
[![License](https://img.shields.io/badge/license-AGPL--3.0--only-orange)](NOTICE)

Forked from [missuo/kumone](https://github.com/missuo/kumone).

</div>

> Melody 是非官方开源项目，与网易云音乐及其关联公司不存在隶属、合作或授权关系。接口和功能可能随网易云音乐服务变化而失效。

## 与上游的区别

- **歌词匹配** — 多平台逐字歌词匹配（网易云 / QQ / 酷狗 / Apple TTML），含合并平台翻译：胜出歌词没有翻译时，自动从其他平台补齐
- **LX 自定义音源** — 常驻 LX 音源引擎，脚本文件导入；有导入音源时优先走 LX，播不了再回落官方取链，支持自动换源与音源更新检查
- **Metal 歌词** — iOS 歌词渲染使用 [MelismaKit](https://github.com/kmgcc/melismakit) 的 Metal 组件，旧版歌词组件已删除
- **AutoMix** — 混音规则与混音设置
- **搜索界面** — 重新做的搜索页样式与交互
- **播放器样式** — 原版五个播放器样式精简为一个
- 已下载 / 下载歌曲入口与封面流体背景选项暂时隐藏（代码保留，后续可恢复）
- Apple Music 歌词为可选入口，需自备第三方插件文件与卡密；本仓库不内置插件，也不内置任何卡密

## 功能

- 🔐 **扫码登录** — 官方 App 扫码，Cookie 本地持久化，自动续期
- 🏠 **推荐** — 每日推荐、私人漫游、心动模式、推荐歌单、雷达歌单、排行榜、新碟上架、推荐歌手
- 🧭 **精选** — 分类歌单无限滚动
- 🎵 **播放** — AVPlayer 引擎，标准 ~ Hi-Res 音质可选，随机 / 循环 / 下一首队列
- 🔓 **灰色歌曲解锁** — 原生实现常见解锁音源
- 🖼 **沉浸播放页** — 封面取色背景 + 大封面 + 大字同步歌词
- 📝 **歌词** — 逐字同步歌词 + 翻译，点击跳转
- 📚 **音乐库** — 我喜欢的音乐、歌单、收藏专辑、关注歌手、最近播放、音乐云盘
- 🔍 **搜索** — 综合 / 单曲 / 歌手 / 专辑 / 歌单
- 🌐 **多语言** — 简体中文与英文界面，跟随系统语言

## 安装

每次发版附带**未签名**的 `Melody-iOS-x.y.z.ipa`（iOS 18+），用侧载工具以自己的 Apple ID 签名安装 —— [AltStore](https://altstore.io)、[SideStore](https://sidestore.io)、[Sideloadly](https://sideloadly.io) 或 Xcode 均可。

更新：设置 → 关于 → **检查更新** 会给出新版下载链接，下载后用同一工具重新安装，登录状态与设置保留。AltStore / SideStore 也可添加源地址 <https://github.com/ili098/Melody/releases/latest/download/altstore.json> 自动追踪发布。装有 TrollStore（巨魔）的设备可在应用内一键自动更新。

## 构建

需要 macOS 与 Xcode 26+。

```bash
xcodebuild -workspace ios/KumoneIOS.xcworkspace -scheme KumoneIOS \
  -configuration Release -destination 'generic/platform=iOS' build
```

## 说明

- 随缘更新，不保证维护节奏，请勿催更
- 只做 iOS，不做 macOS 版；不做 CarPlay
- 只做网易云，不扩展其他平台

## 特别鸣谢

- [missuo/kumone](https://github.com/missuo/kumone)（LGPL-3.0-only）— 上游项目
- [MelismaKit](https://github.com/kmgcc/melismakit)（AGPL-3.0-only，源自 AMLL）— iOS Metal 歌词组件，LICENSE 与 NOTICE 原样保留在 `Vendor/melismakit-ios/`
- [YesPlayMusic](https://github.com/qier222/YesPlayMusic)（MIT，© qier222）— 功能设计参考
- [kaset](https://github.com/sozercan/kaset)（MIT，© sozercan）— UI 设计系统参考
- 开源灰色歌曲解锁服务项目（LGPL-3.0-only）— 音源匹配策略参考
- [LyricsX](https://github.com/ddddxxx/LyricsX)（MPL-2.0，© ddddxxx）— 歌词窗口设计参考

## 许可证

许可栈见 [NOTICE](NOTICE)：上游 Kumone 为 LGPL-3.0-only（[LICENSE](LICENSE) + [COPYING](COPYING)），vendored 的 MelismaKit 为 AGPL-3.0-only，因此 **Melody 整体按 AGPL-3.0-only 分发**。分发构建产物时，须同时提供对应版本源码。

仅供学习交流，音乐数据与版权归各自权利人及音源平台所有。
