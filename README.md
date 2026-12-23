<div align="center">

<img src="https://raw.githubusercontent.com/ryekee/RuaKey/4bd1ca86efe02e254b261148f4a8679d41a40123/docs/en-dashboard.png" width="820" alt="RuaKey dashboard (earlier version)" />

# ⌨️ RuaKey

**A privacy-first keyboard analytics app for macOS.**
*Knows how you type, never what you type.*

[![Download latest](https://img.shields.io/github/v/release/ryekee/RuaKey?label=Download&style=for-the-badge&color=fab387)](https://github.com/ryekee/RuaKey/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/ryekee/RuaKey/total?label=downloads&style=for-the-badge&color=a6e3a1)](https://github.com/ryekee/RuaKey/releases)

macOS 15+ · Apple silicon · [Intel Macs: v1.5.0](https://github.com/ryekee/RuaKey/releases/tag/v1.5.0) · lives in your menu bar

English | [简体中文](README.zh-Hans.md) | [繁體中文](README.zh-Hant.md) | [日本語](README.ja.md)

</div>

---

RuaKey turns your keyboard (and mouse) activity into clean, **local** insights: how fast you type, which keys and shortcuts you lean on, which apps eat your keystrokes, and how it all trends over time.

RuaKey counts **metadata only**. It groups key categories into five-second intervals and totals individual keys and shortcuts by day. It never saves the order of your keystrokes or the text you type.

## 🔒 Privacy is the whole point

- **Your input never leaves this Mac.** No telemetry, no analytics SDKs, no cloud sync.
- **No keystroke content, ever** — only categories and daily per-key counts, never *(time, key)* sequences.
- **Per physical keyboard**, via Apple's `IOHIDManager` — data is grouped by device, not skimmed off a system-wide event stream.
- The app only connects to GitHub to check for and download updates. You can turn off automatic checks.

> You can [read the source](RuaKey/Monitor) to see exactly what RuaKey counts.

## ✨ What you get

- **📊 Dashboard** — today / 7-day / 30-day / lifetime totals, live & peak KPM, delete rate, active streaks, hour-of-day & day-of-week patterns, and a year activity calendar.
- **⌨️ Keyboard heatmap** — your most-pressed keys on a real board, across layouts: **MacBook · 75% · TKL · Alice · HHKB**.
- **🖱️ Mouse** — click & scroll counts and a smooth per-display click heatmap (coordinates are quantized on capture — raw positions never touch disk).
- **📱 Per-app** — which apps get your keystrokes and clicks.
- **📈 7-day comparison** — every stat shows today vs. your last 7 days.
- **🎉 Milestone Confetti** — a full-screen celebration when you set a new 7-day record.
- **🌐 Four languages** — English, 简体中文, 繁體中文, 日本語.
- **🔄 Updates** — Check for updates and install new versions right in RuaKey.

All in a dark terminal/dashboard aesthetic — amber + green, Departure Mono, dense machine-readout panels.

## 📊 Your data, two ways

<img src="https://raw.githubusercontent.com/ryekee/RuaKey/4bd1ca86efe02e254b261148f4a8679d41a40123/docs/en-popover.png" align="right" width="300" alt="Menu bar popover" />

The **window** is the deep dive — totals, speed, heatmaps, per-app breakdowns and long-term trends, all on one terminal-style dashboard.

The **menu bar** is the glance: click the icon for today's keystrokes & clicks, peak KPM, delete rate, and your top key / combo / keyboard / app — plus quick switches for the HUD, KPM mode, and pause — without ever opening the window.

<br clear="all"/>

## 🎚️ Live HUD

A tiny strip that floats over whatever you're working on — your **live KPM**, the **key you just hit**, and **today's running total**, updating as you type:

<div align="center">
<img src="https://raw.githubusercontent.com/ryekee/RuaKey/4bd1ca86efe02e254b261148f4a8679d41a40123/docs/v2-hud-darkbg.gif" width="600" alt="RuaKey live HUD" />
</div>

- **Auto-shows** the instant you start typing and **fades out** when you go idle.
- **Dodges your cursor** — slides out of the way the moment your pointer comes near, so it never blocks what's underneath (toggle it off in Settings).
- Pin it to any of six screen positions, with an adjustable idle timeout.
- **Make it your own** — show, hide and drag-reorder the modules, including a playful **typing cat** that speeds up as your KPM climbs.

## 📥 Install

1. **[Download the latest `.dmg`](https://github.com/ryekee/RuaKey/releases/latest)** and drag **RuaKey** into Applications.
2. Open RuaKey normally. **Developer ID signed and Apple notarized** releases pass Gatekeeper; only a legacy ad-hoc build may still need **right-click → Open** once.
3. Grant **Input Monitoring** when asked, then **quit and relaunch once** — macOS requires a restart to enable it.

Signed releases update through RuaKey's built-in updater and keep the same app identity, so you shouldn't need to grant Input Monitoring again. If you're moving from a legacy ad-hoc build and permission stays denied, remove the old RuaKey entry once and add the current app in **System Settings ▸ Privacy & Security ▸ Input Monitoring**.

<details>
<summary>Build and test</summary>

Install Xcode and XcodeGen on an Apple silicon Mac. The Debug preview uses a separate bundle ID and an in-memory store. It leaves the installed app running.

```sh
./script/build_and_run.sh --test
./script/build_and_run.sh
```

Original RuaKey code is available under the [MIT license](LICENSE). See [NOTICE](NOTICE.md) for separate terms covering branding, artwork and third-party files.

[ryekee.com/work/ruakey](https://ryekee.com/work/ruakey/) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

</details>

---

<div align="center">
<sub>RuaKey records counts, not content. Your words stay yours.</sub>
</div>
