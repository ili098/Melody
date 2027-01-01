<div align="right">

[English](README.en.md) | **简体中文**

</div>

<div align="center">

<img src="docs/icon.png" width="140" alt="Melody" />

# Melody

**Melody 是独立维护的第三方网易云音乐 iOS 播放器，基于 Kumone 开发，加入智能逐字歌词匹配与 LX 自定义音源，类似 Apple Music 风格的动画歌词。**

[![License](https://img.shields.io/github/license/ili098/Melody)](LICENSE)
[![Download](https://img.shields.io/github/v/release/ili098/Melody)](https://github.com/ili098/Melody/releases)
[![Stars](https://img.shields.io/github/stars/ili098/Melody)](https://github.com/ili098/Melody/stargazers)
[![Platform](https://img.shields.io/badge/platform-iOS%2018%2B-blue?logo=apple)](#安装)

[下载 IPA](https://github.com/ili098/Melody/releases/latest) · [问题反馈](https://github.com/ili098/Melody/issues) · [更新记录](https://github.com/ili098/Melody/releases)

Forked from [missuo/kumone](https://github.com/missuo/kumone).

</div>

> Melody 是非官方开源项目，与网易云音乐及其关联公司不存在隶属、合作或授权关系。项目随缘更新，接口和功能可能随网易云音乐服务变化而失效。

## 应用截图

### 基础页面

<p align="center">
  <img src="docs/screenshots/home.jpg" alt="推荐" width="24%">
  <img src="docs/screenshots/daily.jpg" alt="每日推荐" width="24%">
  <img src="docs/screenshots/lyrics-page.jpg" alt="歌词页" width="24%">
  <img src="docs/screenshots/queue.jpg" alt="播放队列" width="24%">
</p>

<p align="center">推荐 · 每日推荐 · 歌词页 · 播放队列</p>

## 歌词

**歌词匹配**　网易云只有整行歌词时，自动去 QQ 音乐、酷狗搜同一首，校验版本后再替换为逐字歌词；也支持 AMLL TTML 与 Apple Music 歌词，Apple Music 歌词为插件扩展，本项目不提供。胜出歌词没有翻译时，自动从其他平台补齐合并。

**Metal 歌词与播放控件**　歌词渲染与播放控件来自 [MelismaKit](https://github.com/kmgcc/melismakit)，逐字同步、翻译同屏，点击歌词跳转到对应位置。沉浸歌词模式下停留 5 秒无操作，控制栏自动隐藏，歌词铺满全屏；轻点屏幕即可唤回。

<p align="center">
  <a href="docs/showcase/lyrics.mp4"><img src="docs/showcase/lyrics.gif" width="320" alt="逐字歌词效果"></a>
</p>

<p align="center">逐字歌词效果</p>

<details>
<summary>Apple Music 歌词入口</summary>

Apple Music 歌词为插件扩展，在「设置 → 歌词匹配」中开启，需自备第三方插件文件与卡密。本项目不提供插件，也不内置任何卡密。

</details>

## 播放与音源

**LX 自定义音源**　常驻 LX 音源引擎，脚本以文件导入。有导入音源时优先走 LX 取链，播不了再回落官方；支持自动换源与音源更新检查。

**AutoMix 智能混音**　参考上游 Kumone 自行加入，含混音规则与混音设置，歌曲衔接自动对拍淡化。

**沉浸播放页**　根据上游播放器界面修改而来，封面取色背景、大封面与大字同步歌词，流动光影背景与重拍暗角移植自 MeloX。支持动态封面，播放时封面动起来；播放器样式只保留一个。

<p align="center">
  <a href="docs/showcase/artwork-1.mp4"><img src="docs/showcase/artwork-1.gif" width="240" alt="动态封面效果一"></a>
  <a href="docs/showcase/artwork-2.mp4"><img src="docs/showcase/artwork-2.gif" width="240" alt="动态封面效果二"></a>
  <a href="docs/showcase/artwork-3.mp4"><img src="docs/showcase/artwork-3.gif" width="240" alt="动态封面效果三"></a>
</p>

<p align="center">动态封面效果</p>

<details>
<summary>音质与灰色歌曲</summary>

标准到 Hi-Res 音质可选，支持随机、循环与下一首队列。灰色歌曲可通过常见解锁音源播放。

</details>

## 发现与音乐库

**推荐与精选**　每日推荐、私人漫游、心动模式、推荐歌单、雷达歌单、排行榜、新碟上架与分类歌单。

**搜索**　综合、单曲、歌手、专辑、歌单，搜索页样式与交互为本 fork 重新设计。

**音乐库**　我喜欢的音乐、歌单、收藏专辑、关注歌手、最近播放与音乐云盘。扫码登录，登录状态本地保存。

**底部栏**　底部栏可自定义显示哪些功能，只留自己需要的；可关闭底部栏标签文字，只显示图标；支持底部边缘模糊，内容滑到栏下时柔和渐隐。

## 功能

- 每日推荐、私人漫游、心动模式、雷达歌单
- 推荐歌单、分类歌单、排行榜、新碟上架、推荐歌手
- 综合 / 单曲 / 歌手 / 专辑 / 歌单搜索
- 我喜欢的音乐、歌单、收藏专辑、关注歌手、最近播放、音乐云盘
- 扫码登录、登录状态本地保存、iCloud 同步设置与接续播放

- LX 自定义音源、自动换源、音源更新检查
- 标准到 Hi-Res 音质、灰色歌曲解锁、歌曲缓存
- 预加载下一首、启动时自动播放、音效预设
- AutoMix 智能混音、自动过渡、响度均衡、混音规则与混音设置

- 歌词匹配、合并平台翻译、Apple TTML 歌词入口
- Metal 逐字歌词、歌词翻译、日文罗马音与汉字读音
- 沉浸歌词全屏、点击歌词跳转
- 动态封面、流动光影背景、重拍暗角、封面渐变背景
- 沉浸与黑胶两种播放页模式、横屏播放页样式
- 主界面环境色、深色 / 浅色主题、VIP 标识开关
- 底部栏自定义显示、关闭标签文字、底部边缘模糊

## 与上游的区别

- 加入歌词匹配（含合并平台翻译）与 LX 自定义音源
- 引入 MelismaKit 的 Metal 歌词与播放控件
- AutoMix 智能混音自行加入（参考上游），含混音规则与混音设置
- 重新设计搜索界面；五个播放器样式精简为一个
- 底部栏自定义显示、关闭标签文字与底部边缘模糊
- 动态封面

## 安装

系统要求为 **iOS 18 或更高版本**。每次发版附带**未签名**的 `Melody-iOS-x.y.z.ipa`，用侧载工具以自己的 Apple ID 签名安装，[AltStore](https://altstore.io)、[SideStore](https://sidestore.io)、[Sideloadly](https://sideloadly.io) 或 Xcode 均可。

AltStore / SideStore 可添加源地址自动追踪发布：

```text
https://github.com/ili098/Melody/releases/latest/download/altstore.json
```

<details>
<summary>更新方式</summary>

设置中检查更新会给出新版下载链接，下载后用同一工具重新安装，登录状态与设置保留。装有 TrollStore（巨魔）的设备可在应用内一键自动更新。

</details>

## 问题反馈

在 [GitHub Issues](https://github.com/ili098/Melody/issues) 反馈，请提供设备型号、系统版本、Melody 版本和复现步骤。随缘更新，不保证维护节奏，请勿催更。

## 从源码构建

需要 macOS 与 Xcode 26+。

```bash
xcodebuild -workspace ios/KumoneIOS.xcworkspace -scheme KumoneIOS \
  -configuration Release -destination 'generic/platform=iOS' build
```

## 说明

- 只做 iOS，不做 macOS 版
- 目前仅支持网易云，后续会考虑扩展其他平台

## 特别鸣谢

- [missuo/kumone](https://github.com/missuo/kumone)（LGPL-3.0-only）— 上游项目，基础界面与播放来自上游，沉浸模式根据上游播放器界面修改
- [MelismaKit](https://github.com/kmgcc/melismakit)（AGPL-3.0-only，源自 AMLL）— Metal 歌词与播放控件
- [MeloX](https://github.com/youshen2/MeloX)（GPL-3.0）— 流动光影背景与重拍暗角
- [LX Music](https://github.com/lyswhut/lx-music-mobile)（Apache-2.0）— LX 自定义音源规范与脚本环境

## 免责声明与许可

- Melody 是非官方开源项目，与网易云音乐及其关联公司不存在隶属、合作或授权关系。接口和功能可能随网易云音乐服务变化而失效。
- 本项目出于学习与研究目的开发，仅供个人学习交流。Melody 不对 AGPL-3.0 覆盖的主体代码附加额外限制；第三方代码、资源和模型仍按各自独立许可证使用，见下方来源声明。
- 本项目不托管、不转载、不分发任何音乐内容，不运行服务端。LX 自定义音源由用户自行导入，音源脚本与取链行为由用户自行负责。
- 使用者应自行遵守所在地法律法规、网易云音乐服务条款以及音乐内容的版权要求；音乐数据与版权归各自权利人及音源平台所有。
- 项目按许可证所述不提供任何担保，因使用本项目产生的风险由使用者自行承担。
- 上游 Kumone 为 LGPL-3.0-only（[LICENSES/LGPL-3.0-only.txt](LICENSES/LGPL-3.0-only.txt) + [COPYING](COPYING)），vendored 的 MelismaKit 为 AGPL-3.0-only，MeloX 流动光影背景为 GPL-3.0，因此 **Melody 整体按 AGPL-3.0-only 分发**（根目录 [LICENSE](LICENSE)）。分发构建产物时，须同时提供对应版本源码。

<details>
<summary>第三方许可与来源声明</summary>

- [NOTICE](NOTICE) — 许可栈与来源说明
- [Vendor/melismakit-ios/LICENSE](Vendor/melismakit-ios/LICENSE) 与 [Vendor/melismakit-ios/NOTICE](Vendor/melismakit-ios/NOTICE) — MelismaKit 许可与归属，原样保留

</details>
