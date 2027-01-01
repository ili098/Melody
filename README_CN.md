> [!IMPORTANT]
> 本仓库与网易云音乐没有任何关系，也不包含任何网易云音乐的域名和 API 地址。

<div align="right">

[English](README.md) | **简体中文**

</div>

<div align="center">

<img src="docs/icon.png" width="140" alt="Melody" />

# Melody

**原生 macOS 与 iOS 音乐播放器**

SwiftUI 编写 · 无第三方服务器 · Sparkle 自动更新

[![Platform](https://img.shields.io/badge/platform-macOS%2015%2B%20%7C%20iOS%2018%2B-blue?logo=apple)](#构建)
[![Swift](https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white)](Package.swift)
[![License](https://img.shields.io/badge/license-AGPL--3.0--only-orange)](NOTICE)

</div>

## 关于本项目

**Melody** 是基于 [missuo/kumone](https://github.com/missuo/kumone) 的非官方 fork，
由 **Well** 修改。原项目 Kumone（雲の音）的功能与设计保留在此，下列改动为本 fork 新增或调整。

### 本 fork 的改动

- **歌词匹配** — 多平台逐字歌词匹配（网易云 / QQ / 酷狗 / Apple TTML），含合并平台翻译：
  胜出歌词没有翻译时自动从其他平台补齐
- **LX 自定义音源** — 常驻 LX 音源引擎，脚本文件导入；有导入音源时优先走 LX，
  播不了再回落官方取链；支持自动换源与音源更新检查
- **Metal 新版歌词** — iOS 歌词渲染换成 [MelismaKit](https://github.com/kmgcc/melismakit)
  的 Metal 组件（本地 vendor 上游 1.3.0；唯一源码调整是点击高亮方框左右各多留 12pt，
  代码内有 `Melody:` 注释标注）；旧版歌词组件已删除
- **AutoMix** — 混音规则与混音设置（交叉淡化 / 人声分离过渡）
- **搜索界面** — 本 fork 的搜索页样式与交互
- **播放器样式只剩一个** — 原版五个播放器样式已精简为一个
- **暂时隐藏** — 已下载 / 下载歌曲入口与封面流体背景选项暂时移除界面（代码保留，后续可恢复）

Apple Music 歌词为可选入口：需要自备第三方插件文件与卡密，导入后在歌词匹配里启用；
本仓库**不内置**该插件，也不内置任何卡密。

### 边界说明

- 随缘更新，不保证维护节奏，请勿催更
- 不做 CarPlay
- 只做网易云，不扩展其他平台

## 功能

- 🔐 **扫码登录** — 官方 App 扫码，Cookie 本地持久化，自动续期
- 🏠 **推荐** — 每日推荐、私人漫游、心动模式、推荐歌单、雷达歌单、排行榜、新碟上架、推荐歌手
- 🧭 **精选** — 分类歌单（精品 / 官方 / 排行榜 / 场景分类）无限滚动
- 🎵 **播放** — AVPlayer 引擎，标准 ~ Hi-Res 音质可选（黑胶 VIP 可播无损，自动回落），随机 / 单曲循环 / 列表循环，下一首播放队列，灰色歌曲识别
- 🔓 **灰色歌曲解锁** — 原生实现常见解锁音源（pyncmd / 酷我 / 酷狗），无版权或试听歌曲自动匹配第三方音源
- 🖼 **沉浸播放页** — 封面取色渐变背景 + 大封面 + 大字同步歌词
- 📻 **私人漫游** — 沉浸式 FM 页面，不喜欢 / 切歌
- 📝 **歌词** — 逐字同步歌词 + 翻译，点击跳转
- 🪟 **桌面歌词**（macOS）— 悬浮置顶歌词（含翻译），可拖动、位置持久化
- 📚 **音乐库** — 我喜欢的音乐、创建 / 收藏的歌单、收藏专辑、关注歌手、最近播放、音乐云盘
- 🔍 **搜索** — 综合 / 单曲 / 歌手 / 专辑 / 歌单
- ☁️ **iCloud 同步** — 多设备接续播放、设置偏好及登录态同步（见 [iCloud 同步说明](docs/icloud-sync/icloud-sync.md)）
- 🌐 **多语言** — 简体中文与英文界面，跟随系统语言

## 安装

### macOS

要求 macOS 15+（Universal：Apple Silicon 与 Intel 均支持）。

从 [Releases](https://github.com/ili098/kumone/releases/latest) 下载最新的
`Melody-x.y.z.zip`，解压后拖入「应用程序」。内置 Sparkle 自动更新
（菜单栏 Melody → 检查更新…）。

### iOS / iPadOS（侧载）

每次发版附带**未签名**的 `Melody-iOS-x.y.z.ipa`（iOS 18+）。Melody 是非官方客户端，
不会上架 App Store，请用侧载工具以自己的 Apple ID 签名安装 ——
[AltStore](https://altstore.io)、[SideStore](https://sidestore.io)、
[Sideloadly](https://sideloadly.io) 或 Xcode 均可。

更新：设置 → 关于 → **检查更新** 会提示新版本并给出下载链接，下载新 IPA 后用同一工具
重新安装即可，登录状态与设置保留。AltStore / SideStore 也可添加源地址
<https://github.com/ili098/kumone/releases/latest/download/altstore.json> 自动追踪发布。

装有 TrollStore（巨魔）的设备可在应用内一键自动更新；普通侧载则打开下载页手动重装。

## 构建

要求 macOS 15+、Xcode 26+。

```bash
swift build                    # 编译
Scripts/build-app.sh           # 打包 .app（输出 .build/app/Melody.app）
Scripts/compile_and_run.sh     # 杀进程 → 重新打包 → 启动
```

## Credits

- [missuo/kumone](https://github.com/missuo/kumone)（LGPL-3.0-only）— 本 fork 的上游项目
- [MelismaKit](https://github.com/kmgcc/melismakit)（AGPL-3.0-only，源自 AMLL）— iOS Metal 歌词组件，
  LICENSE 与 NOTICE 原样保留在 `Vendor/melismakit-ios/`
- [YesPlayMusic](https://github.com/qier222/YesPlayMusic)（MIT，© qier222）— 功能设计参考
- [kaset](https://github.com/sozercan/kaset)（MIT，© sozercan）— UI 设计系统参考
- 开源灰色歌曲解锁服务项目（LGPL-3.0-only）— 音源匹配策略参考
- [LyricsX](https://github.com/ddddxxx/LyricsX)（MPL-2.0，© ddddxxx）— 桌面歌词窗口设计参考

## 协议

许可栈见 [NOTICE](NOTICE)：上游 Kumone 为 LGPL-3.0-only（[LICENSE](LICENSE) +
[COPYING](COPYING)），vendored 的 MelismaKit 为 AGPL-3.0-only，因此 **Melody 整体
按 AGPL-3.0-only 分发**。分发构建产物时，须同时提供对应版本源码。

仅供学习交流，音乐数据与版权归各自权利人及音源平台所有。
