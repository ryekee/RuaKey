<div align="center">

<img src="https://raw.githubusercontent.com/ryekee/RuaKey/4bd1ca86efe02e254b261148f4a8679d41a40123/docs/zhs-dashboard.png" width="820" alt="RuaKey 概览（早期版本）" />

# ⌨️ RuaKey

**一款隐私优先的 macOS 键盘统计 App。**
*见你所键，不窥你所言*

[![Download latest](https://img.shields.io/github/v/release/ryekee/RuaKey?label=Download&style=for-the-badge&color=fab387)](https://github.com/ryekee/RuaKey/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/ryekee/RuaKey/total?label=downloads&style=for-the-badge&color=a6e3a1)](https://github.com/ryekee/RuaKey/releases)

macOS 15+ · Apple silicon · [Intel 版 v1.5.0](https://github.com/ryekee/RuaKey/releases/tag/v1.5.0) · 常驻菜单栏

[English](README.md) | 简体中文 | [繁體中文](README.zh-Hant.md) | [日本語](README.ja.md)

</div>

---

RuaKey 把你的键盘（和鼠标）活动变成清晰、**只存于本机**的统计：你打字有多快、最依赖哪些键和快捷键、击键都花在哪些 app 上，以及这一切随时间的走势。

RuaKey 只统计**元数据**。按键类别每 5 秒汇总一次，单个按键和快捷键按天计数。它不保存击键顺序，也不记录你输入的文字。

## 🔒 隐私就是全部

- **你的输入永不离开这台 Mac**。没有遥测、没有分析 SDK、没有云同步。
- **绝不记录击键内容**——只有类别和每日每键计数，从不保存（时间，键）序列。
- **按物理键盘统计**，基于 Apple 的 `IOHIDManager`——数据按设备分组，而不是从系统级事件流里捞取。
- App 只在检查和下载更新时连接 GitHub。你可以关闭自动检查。

> 你可以直接[查看源码](RuaKey/Monitor)，了解 RuaKey 统计了哪些信息。

## ✨ 你会得到什么

- **📊 仪表盘**——今日 / 7 天 / 30 天 / 累计总量、实时与峰值 KPM、删除率、连续活跃天数、时段与星期分布，以及全年活动日历。
- **⌨️ 键盘热力图**——把你最常按的键画在一块真实键盘上，多种配列可选：**MacBook · 75% · TKL · Alice · HHKB**。
- **🖱️ 鼠标**——点击与滚动计数，以及平滑的按屏幕点击热力图（坐标在采集时即被量化——原始位置从不落盘）。
- **📱 按应用**——你的击键和点击都花在哪些 app 上。
- **📈 7 日对比**——每项数据都给出今天与最近 7 天的对照。
- **🎉 里程碑彩带**——刷新 7 日纪录时的全屏庆祝。
- **🌐 四种语言**——English、简体中文、繁體中文、日本語。
- **🔄 应用内更新**，可直接在 RuaKey 里检查并安装新版本。

一切都在深色的终端 / 仪表盘美学里——琥珀与绿、Departure Mono、高密度的机器读数面板。

## 📊 数据，两种看法

<img src="https://raw.githubusercontent.com/ryekee/RuaKey/4bd1ca86efe02e254b261148f4a8679d41a40123/docs/zhs-popover.png" align="right" width="300" alt="Menu bar popover" />

**主窗口**用来深挖——总量、速度、热力图、按应用拆解与长期趋势，都在一块终端风格的仪表盘上。

**菜单栏**用来一瞥：点一下图标，就能看到今天的击键与点击、峰值 KPM、删除率，以及最常用的键 / 组合键 / 键盘 / app——还有 HUD、KPM 模式与暂停的快捷开关——全程不必打开主窗口。

<br clear="all"/>

## 🎚️ 实时 HUD

一条小小的悬浮条，浮在你手头的任何工作之上——**实时 KPM**、**刚按下的键**、**今日累计**，随你的敲击实时更新：

<div align="center">
<img src="https://raw.githubusercontent.com/ryekee/RuaKey/4bd1ca86efe02e254b261148f4a8679d41a40123/docs/v2-hud-darkbg.gif" width="600" alt="RuaKey live HUD" />
</div>

- 开始打字的瞬间**自动出现**，空闲时**淡出**。
- **会躲开光标**——光标一靠近就自动让开，绝不挡住下面的内容（可在设置里关闭）。
- 可固定在屏幕六个位置之一，空闲超时可调。
- **按自己的习惯来**——各模块可显示、隐藏、拖拽排序，还有一只随 KPM 升高越敲越快的**打字猫**。

## 📥 安装

1. **[下载最新的 `.dmg`](https://github.com/ryekee/RuaKey/releases/latest)**，把 **RuaKey** 拖进「应用程序」。
2. 正常打开 RuaKey。经过 **Developer ID 签名和 Apple 公证**的版本可直接通过 Gatekeeper；只有旧 ad-hoc 版本可能仍需执行一次**右键 → 打开**。
3. 按提示授予**输入监听**权限，然后**退出并重启一次**——macOS 要求重启 App 才能生效。

正式签名版通过 RuaKey 内置更新器安装，并保持同一 App 身份，不应再次要求输入监听权限。如果你从旧 ad-hoc 版本升级后权限仍被拒绝，请在**系统设置 ▸ 隐私与安全性 ▸ 输入监听**中移除旧 RuaKey 条目一次，再添加当前 App。

<details>
<summary>构建与测试</summary>

在 Apple 芯片 Mac 上安装 Xcode 和 XcodeGen。Debug 预览使用独立标识和内存数据库，已安装的正式版可以继续运行。

```sh
./script/build_and_run.sh --test
./script/build_and_run.sh
```

RuaKey 自有代码采用 [MIT 许可](LICENSE)。品牌、美术和第三方素材的权利说明见 [NOTICE](NOTICE.md)。

[ryekee.com/work/ruakey](https://ryekee.com/work/ruakey/) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

</details>

---

<div align="center">
<sub>RuaKey 只记录次数，不记录内容。你的文字只属于你。</sub>
</div>
