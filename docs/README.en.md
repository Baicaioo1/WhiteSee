<div align="center">

<img src="../windows/assets/app_icon_256.png" alt="WhiteSee" width="72" height="72" />

# WhiteSee

Minimal frosted-glass viewer for photos, Live Photos, and 4K 60fps video

<p>
  <a href="https://github.com/Baicaioo1/WhiteSee/releases/tag/v1.11.27"><img src="https://img.shields.io/badge/release-v1.11.27-0A84FF?style=flat-square&labelColor=18181B" alt="Release v1.11.27" /></a>
  <img src="https://img.shields.io/badge/platform-macOS%2015%2B%20%7C%20Windows%2010%2F11-27272A?style=flat-square&labelColor=18181B" alt="Platform" />
  <a href="https://github.com/Baicaioo1/WhiteSee/actions"><img src="https://img.shields.io/github/actions/workflow/status/Baicaioo1/WhiteSee/release.yml?branch=main&style=flat-square&label=CI&labelColor=18181B" alt="CI Status" /></a>
  <a href="../LICENSE"><img src="https://img.shields.io/badge/license-MIT-27272A?style=flat-square&labelColor=18181B" alt="MIT License" /></a>
</p>

[Download](#download) · [Features](#features) · [Changelog](../CHANGELOG.md) · [简体中文](../README.md)

<br />

<img src="assets/screenshots/viewer-photo.webp" width="860" alt="WhiteSee photo viewer" />

</div>

<a id="download"></a>

## Download

| Platform | Packages | Requirements |
| :--- | :--- | :--- |
| **macOS** | [PKG](https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.27/WhiteSee-1.11.27-macOS-Universal.pkg) · [DMG](https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.27/WhiteSee-1.11.27-macOS-Universal.dmg) | macOS 15+ · Apple Silicon / Intel |
| **Windows** | [Setup](https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.27/WhiteSee-1.11.27-Windows-x64-Setup.exe) · [Portable](https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.27/WhiteSee-1.11.27-Windows-x64-Portable.zip) | Windows 10/11 (x64) |

<sub>Current release: `v1.11.27` · All versions: [GitHub Releases](https://github.com/Baicaioo1/WhiteSee/releases)</sub>

<a id="features"></a>

## Features

- **Native on both platforms** — Swift / AppKit on macOS and PySide6 / Qt6 on Windows, sharing a unified frosted-glass language.
- **4K 60fps zero-copy video** — Hardware-decoded playback via D3D11 `QRhi` and AVFoundation with a 16-tile scrubber preview and frame stepping.
- **A/B comparison** — Side-by-side and overlay-slider modes with aspect-aware sizing, synced zoom, audio switching, and quick cull.
- **Live Photos & broad formats** — 47+ image formats (RAW / PSD / HEIC / AVIF), 21 video containers, Live Photo pairing, and built-in conversion.
- **Crop, pin & offline OCR** — 8-handle crop, trim transparency, desktop pins, EXIF/histogram panel, and on-device OCR.
- **In-app updates** — Release checks, package integrity verification, and streamlined macOS `.pkg` / Windows upgrades.

<table>
  <tr>
    <td width="50%" align="center">
      <img src="assets/screenshots/video-scrubber.webp" width="420" alt="4K60 video scrubber" /><br />
      <sub>4K 60fps playback with 16-tile scrubber preview</sub>
    </td>
    <td width="50%" align="center">
      <img src="assets/screenshots/settings.webp" width="420" alt="Preferences" /><br />
      <sub>Unified two-pane preferences</sub>
    </td>
  </tr>
</table>

<details>
<summary><strong>What's New · v1.11.27 (Build 49)</strong></summary>

- Smooth macOS thumbnail strip scrolling driven directly via `NSScrollView` bridge, instant cancellation for offscreen loads, and enlarged thumbnail cache.
- Added one-click `.pkg` installer deletion on the ready screen and amber cleanup prompt card after upgrading or checking up-to-date.
- Expanded regression tests to 288 passing checks and synced Windows to `v1.11.27`.

Full history in [CHANGELOG.md](../CHANGELOG.md).
</details>

<details>
<summary><strong>4K 60fps Hardware Benchmark</strong></summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/perf-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="assets/perf-light.svg" />
    <img src="assets/perf-dark.svg" width="840" alt="4K 59.94fps playback benchmark" />
  </picture>
</p>

| Render Path | Measured FPS | P50 / P95 Interval | `>28ms` Drops |
| :--- | :---: | :---: | :---: |
| `QVideoSink` software (`v1.11.14`) | ~50–52 fps | — | Occasional |
| **`QVideoWidget` D3D11 (`v1.11.15+`)** | **61.79 fps** | **16.54 / 18.29 ms** | **0** |

<sub>Windows 11, `3840×2160` 59.94fps H.264 High Profile, frosted glass enabled.</sub>

</details>

<details>
<summary><strong>Shortcuts</strong></summary>

| Shortcut | Action |
| :--- | :--- |
| `←` / `→` or `A` / `D` | Previous / next item |
| Scroll / Middle-drag | Zoom (or browse) / pan |
| `B` / `Space` / `[` `]` | A/B compare / play-pause / frame step |
| `1` / `0` / `F` / `Tab` | `1:1` / fit window / fullscreen / pin bars |
| `C` / `P` / `O` / `I` / `G` | Crop / pin / offline OCR / EXIF / grid gallery |
| `Ctrl+S` / `Delete` / `,` | Export & convert / trash / preferences |

</details>

<details>
<summary><strong>First Launch &amp; Permissions</strong></summary>

- **macOS**: Ad-hoc signed open-source builds. Allow first launch under **System Settings → Privacy & Security → Open Anyway**, then grant folder access when prompted.
- **Windows**: `Setup.exe` installs per-user without admin rights; portable zip includes a one-click association script.

</details>

<details>
<summary><strong>Architecture &amp; Build</strong></summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/architecture-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="assets/architecture-light.svg" />
    <img src="assets/architecture-dark.svg" width="840" alt="WhiteSee architecture" />
  </picture>
</p>

```sh
# macOS (Xcode required)
cd macos && ./upload_release.sh

# Windows (Python 3.12+)
cd windows && python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt pyinstaller
.\.venv\Scripts\python.exe -m PyInstaller --noconfirm WhiteSee.spec --distpath dist
```

</details>

<br />

<div align="center">

<sub>[WhitePin](https://github.com/Baicaioo1/WhitePin) · [WhiteSee](https://github.com/Baicaioo1/WhiteSee) · [WhiteDesk](https://github.com/Baicaioo1/WhiteDesk) · [WhitePaste](https://github.com/Baicaioo1/WhitePaste)</sub><br />
<sub>MIT License © 2026 Baicaioo1</sub>

</div>
