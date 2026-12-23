<img src="site/assets/logo-128.png" width="88" alt="RuaKey">

# RuaKey

English · [简体中文](README.zh-Hans.md) · [繁體中文](README.zh-Hant.md) · [日本語](README.ja.md)

**Local keyboard and mouse statistics for macOS**

[**Download for Apple silicon**](https://github.com/ryekee/RuaKey/releases/latest) · macOS 15+ · [Last Intel release 1.5.0](https://github.com/ryekee/RuaKey/releases/tag/v1.5.0)

RuaKey shows how your typing speed changes, which keys you use most and how your work is distributed across apps and keyboards. The menu bar shows live activity. A floating display and a typing companion are optional.

## Privacy

Input statistics stay on this Mac. RuaKey stores counts by key category in five-second intervals. Counts for individual keys, shortcut combinations and mouse click grid cells are grouped by day. It never saves typed text, a sequence of keys or raw mouse coordinates. Only the updater connects to GitHub to check for and download updates. You can disable automatic checks.

## Installation

Open the signed and notarized DMG, drag RuaKey to Applications, and launch it. Grant Input Monitoring when prompted, then quit and reopen RuaKey once.

## Build and test

Install Xcode and XcodeGen on an Apple silicon Mac. The Debug preview uses a separate bundle ID and an in-memory store. It leaves the installed app running.

```sh
./script/build_and_run.sh --test
./script/build_and_run.sh
```

Original RuaKey code is available under the [MIT license](LICENSE). See [NOTICE](NOTICE.md) for separate terms covering branding, artwork and third-party files.

[ruakey.ryek.ee](https://ruakey.ryek.ee/) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)
