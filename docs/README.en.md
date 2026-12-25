<div align="center">

<br />

<img src="../windows/assets/app_icon_256.png" width="88" height="88" alt="WhiteSee Logo" />

# WhiteSee

**Cross-platform native image, Live Photo, and 4K 60fps video viewer blending minimal frosted-glass aesthetics with zero-copy hardware speed**

[简体中文](../README.md) | **English (Current)**

[![Version](https://img.shields.io/badge/version-v1.11.27-38BDF8?style=flat-square&labelColor=0F172A)](../CHANGELOG.md)
[![Build](https://img.shields.io/badge/build-49-64748B?style=flat-square&labelColor=0F172A)](../macos/Info.plist)
[![Platforms](https://img.shields.io/badge/platform-macOS%2015%2B%20%7C%20Windows%2010%2F11-2563EB?style=flat-square&labelColor=0F172A)](#download)
[![Formats](https://img.shields.io/badge/formats-47%2B%20img%20%C2%B7%2021%20vid-0EA5E9?style=flat-square&labelColor=0F172A)](#supported-formats)
[![Video](https://img.shields.io/badge/4K60-D3D11%20QRhi%20Zero--Copy-10B981?style=flat-square&labelColor=0F172A)](#4k-60fps-zero-copy-benchmark)
[![Releases](https://img.shields.io/github/downloads/Baicaioo1/WhiteSee/total?label=downloads&style=flat-square&color=F59E0B&labelColor=0F172A)](https://github.com/Baicaioo1/WhiteSee/releases)
[![License](https://img.shields.io/badge/license-MIT-64748B?style=flat-square&labelColor=0F172A)](../LICENSE)

<br />

**[Download](#download)** &nbsp;·&nbsp; **[What's New](#whats-new)** &nbsp;·&nbsp; **[Visual Tour](#visual-tour)** &nbsp;·&nbsp; **[4K60 Benchmark](#4k-60fps-zero-copy-benchmark)** &nbsp;·&nbsp; **[Architecture](#dual-platform-architecture)** &nbsp;·&nbsp; **[Changelog](../CHANGELOG.md)**

<br />

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/hero-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="assets/hero-light.svg" />
  <img src="assets/hero-dark.svg" width="900" alt="WhiteSee cross-platform frosted-glass image and 4K60 video viewer" />
</picture>

</div>

<br />

> You shouldn't have to choose between design and performance—or split photos, Live Photos, and videos across three apps.
>
> **WhiteSee** features independent native implementations—**Swift / AppKit** on macOS and **PySide6 / Qt6** on Windows—unified by a deep obsidian frosted-glass design language, **4K 59.94fps zero-copy hardware video playback**, a **16-tile high-res scrubber preview**, **format conversion**, and **in-app hot updates**.

<br />

<a id="download"></a>

## Download

<table>
  <thead>
    <tr>
      <th align="left">Platform</th>
      <th align="left">Requirements</th>
      <th align="left">Direct Download (latest v1.11.27)</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td><strong>Windows</strong></td>
      <td>Windows 10 / 11 (x64)</td>
      <td>
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.27/WhiteSee-1.11.27-Windows-x64-Setup.exe"><img src="https://img.shields.io/badge/Setup-x64-2B7DA3?style=flat-square&labelColor=0F172A" height="26" alt="Windows Setup x64"></a>&nbsp;
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.27/WhiteSee-1.11.27-Windows-x64-Portable.zip"><img src="https://img.shields.io/badge/Portable-x64-559EC4?style=flat-square&labelColor=0F172A" height="26" alt="Windows Portable x64"></a>
      </td>
    </tr>
    <tr>
      <td><strong>macOS</strong></td>
      <td>macOS 15+ (Apple Silicon &amp; Intel)</td>
      <td>
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.27/WhiteSee-1.11.27-macOS-Universal.dmg"><img src="https://img.shields.io/badge/DMG-Universal-111827?style=flat-square&labelColor=0F172A&logo=apple&logoColor=white" height="26" alt="macOS DMG"></a>&nbsp;
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.27/WhiteSee-1.11.27-macOS-Universal.pkg"><img src="https://img.shields.io/badge/PKG-Universal-0A84FF?style=flat-square&labelColor=0F172A&logo=apple&logoColor=white" height="26" alt="macOS PKG"></a>
      </td>
    </tr>
  </tbody>
</table>

- **Windows (64-bit)**: **Setup x64 (`.exe`)** installs without admin privileges and registers shortcuts and context menus. **Portable x64** includes a one-click batch script for per-user file associations.
- **macOS (15+ Universal)**: Both **DMG** and **PKG** support Apple Silicon and Intel Macs. These open-source builds are ad-hoc signed; if Gatekeeper blocks first launch, allow it under **System Settings → Privacy & Security → Open Anyway**.

> All releases and checksums: [GitHub Releases](https://github.com/Baicaioo1/WhiteSee/releases).

<a id="whats-new"></a>

## What's New

### v1.11.27 (Current · Build 49)

- **Smooth macOS Thumbnail Scrolling & Post-Update `.pkg` Delete Prompt**: Refactored `ThumbnailStripView` to drive the underlying `NSScrollView` directly via `ThumbnailScrollController` (`@State` on parent, observed only by slider) with cancellable `ThumbnailLoader`, instant cache hits, conditional cell shadows, and a 600-item / 96 MB cache (`.positiveInfinity` tolerance for small video thumbnails); added an immediate delete button on `.readyToInstall` and a post-update leftover `.pkg` delete banner inside `.whatsNew`/`.upToDate` (`SelfTest`: 288 checks). Synced Windows to `v1.11.27`.

<details>
<summary>View previous releases (full history in CHANGELOG.md)</summary>

#### v1.11.26
- Switched shared `ThumbnailStripView` (single-view gallery and A/B compare picker strip) from `.scrollIndicators(.hidden)` to `ScrollView(.horizontal, showsIndicators: false)` + `.scrollIndicators(.never)` so macOS never renders a native `NSScroller` above the custom slider under external-mouse/legacy scrollbar policies; added hierarchy regression check (`SelfTest`: 285 checks). Synced Windows to `v1.11.26`.

#### v1.11.25
- Replaced in-app silent swap/relaunch on macOS with accelerated download + `xar!` integrity validation + quarantine clearing + native `Installer.app` handoff (with Reveal in Finder & Quit buttons); isolated single-view normal window persistence (default `1080×720`, dedicated `savedNormalWindowFrame` key on macOS, `_pre_compare_geometry` guard on close on both platforms) and restrained A/B compare adaptive window caps with async session guards (`SelfTest`: 284 checks).

#### v1.11.24
- Added dual-platform A/B photo & video comparison (`B` / toolbar / context menu) with adaptive window sizing, Side-by-Side and Overlay Curtain Slider modes, synchronized zoom/pan & dual video playback/audio switching; removed bottom status-bar drag divider on macOS (narrowed bottom resize strip on Windows); added spring-enlarging thumbnail slider with glow and persistent thumbnail-area wheel scroll toggle; completed macOS & Windows stability/crash hardening (`SelfTest`: 287 checks).

#### v1.11.23
- Replaced backgrounded `nohup ... &` (killed by `authtrampoline` teardown) with two-phase synchronous atomic swap + direct disk `Info.plist` version verification + detached user-session `Darwin.posix_spawn(POSIX_SPAWN_SETSID)` relaunch; fixed `CACHE_DIR` ordering before `LOG_DIR` (read-only `/` failure), added `EXIT trap` log chown, and added real `cwd=/` swap test in `SelfTest` (277 checks). Synced Windows to `v1.11.23`.

#### v1.11.22
- Removed native child `QVideoWidget` on Windows (fixing video/Live Photo freeze, twitching, and toolbar click loss), restored alien `QVideoSink` → `ImageCanvas` pipeline with orientation correction & 10-bit HEVC transcode fallback, fixed Windows video adaptive scaling, and hardened macOS update scripts and Xcode 27.3 / Swift 6.4 build compatibility.

#### v1.11.21
- Moved macOS `SettingsView` from a window-modal SwiftUI `.sheet` to an independent non-modal `NSWindow` (`AppCoordinator.showSettings(for:)` / `closeSettingsWindow()` with live theme syncing), implemented `applicationShouldTerminate` returning `.terminateNow`, hardened `UpdateChecker.terminateForUpdate()`, and added `SelfTest` coverage. Synced Windows to `v1.11.21`.

#### v1.11.20
- Disabled auto-center scroll on direct thumbnail clicks across both platforms, switched thumbnail borders to pure continuous lines with soft outer glow, and upgraded Windows frosted backdrop to up to `768px` true Gaussian blur with fixed coordinate alignment and wrapped file paths.

#### v1.11.19
- Fixed macOS update hang after authorization by dismissing attached SwiftUI sheets before `NSApp.terminate(nil)` with `SIGTERM`/`SIGKILL` escalation, `sudo -H -u` relaunch, and diagnostic logs; hardened Windows nested-dialog quit path.

#### v1.11.18
- Eliminated jagged button and frosted-glass edges on both platforms (`SmoothButton`/`IconButton`, direct vector SVG rendering, native macOS `maskImage`, `.continuous` corners).

#### v1.11.17
- Persistent SHA-256-verified update caching, 4-way parallel Range GitHub download acceleration, deadlock-free macOS admin-install auto-swap, and post-update version popup on both platforms.

#### v1.11.16
- Fixed macOS floating inspector centering/click-snap bug on auto-hide and synced both platforms to `v1.11.16`.

#### v1.11.15
- Upgraded Windows video playback to `QVideoWidget` + D3D11 `QRhi` zero-copy hardware presentation (full-rate 4K 59.94fps H.264 with canvas fallback on transform/capture) and dynamic non-overlapping control bars with topmost translucent `ToastHUD` / `VideoPreviewPopup`.

#### v1.11.14
- Added cached high-DPI bitmaps for the 16-tile video scrubber and SVG icons, switched to `PreciseTimer` with dirty-rect updates, and suspended DWM Acrylic during active video playback to stop dropped frames.

#### v1.11.13
- Rebuilt Windows canvas rendering to draw `QImage` directly with async first-frame decoding and deferred keyframe filmstrip generation; improved dark-mode `QComboBox`/checkbox contrast and fixed macOS `MediaPlayer.swift` build error.

#### v1.11.12
- Expanded scrubber filmstrip to 16 high-res tiles across both platforms (`BICUBIC` via PyAV on Windows, `.high` interpolation on macOS), broadened video compatibility to 21 formats, added persistent volume slider, and refined macOS `InspectorView` bounds.

#### v1.11.11
- Fixed Windows 11 frameless native caption button ghosting, restored macOS canvas keyboard focus after actions/dialogs, persisted filmstrip toggle state, streamlined welcome screen, and enabled background recursive folder indexing.

→ [Full CHANGELOG.md](../CHANGELOG.md) · [All Releases](https://github.com/Baicaioo1/WhiteSee/releases)
</details>

<a id="visual-tour"></a>

## Visual Tour

<div align="center">

<img src="assets/screenshots/viewer-photo.webp" width="900" alt="WhiteSee frosted-glass photo viewer with bottom filmstrip and right EXIF / RGB histogram inspector" />

<sub>**Immersive Photo Viewer** — Acrylic floating toolbars, resizable bottom thumbnail filmstrip, EXIF metadata, and smooth 256-bin RGB histogram.</sub>

<br /><br />

<img src="assets/screenshots/video-scrubber.webp" width="900" alt="WhiteSee hardware video player with 16-tile scrubber strip, hover preview popup, and volume controls" />

<sub>**4K60 Hardware Video & Scrubber** — 16-tile filmstrip track, real-time hover preview popup, persistent volume control, `[ / ]` frame stepping, and one-click snapshot export.</sub>

<br /><br />

<table>
  <tr>
    <td width="50%" align="center">
      <img src="assets/screenshots/welcome.webp" width="430" alt="WhiteSee minimal welcome screen" /><br />
      <sub><strong>Minimal Frameless Welcome Screen</strong><br />Clean primary "Open Image" entry with folder browsing, file associations, and recent history toggle.</sub>
    </td>
    <td width="50%" align="center">
      <img src="assets/screenshots/settings.webp" width="430" alt="WhiteSee two-column preferences dialog" /><br />
      <sub><strong>Unified Two-Column Preferences</strong><br />Covers frosted-glass appearance, auto-hiding toolbars, multi-window policy, format associations, and hot updates.</sub>
    </td>
  </tr>
</table>

</div>

## Core Highlights

| Capability | macOS (Swift / AppKit) | Windows (PySide6 / Qt6) |
| :--- | :---: | :---: |
| Frosted-Glass UI & Auto-Hiding Bars | Native translucency + edge reveal | DWM Acrylic + PotPlayer-style auto-hide |
| Smooth Zoom & Anti-Aliasing | Native CoreGraphics rendering | 60fps zoom + Mipmap pyramid |
| 4K 60fps Video Playback | AVFoundation hardware decode | `QVideoWidget` + D3D11 `QRhi` zero-copy |
| 16-Tile Scrubber & Volume Control | High-quality interpolation + persistent volume | PyAV `BICUBIC` strip + topmost preview popup |
| Live Photos & 21 Video Formats | `VideoCompatibilityBridge` fallback | PyAV auto remux / transcode fallback |
| Image / Video / Live Conversion | Single/batch, GIF, MP4/MOV, frames & Live | Same, plus image-to-MP4 slideshow export |
| Crop, Desktop Pin & Offline OCR | 8-handle crop, auto-trim, pins & Vision | 8-handle crop, auto-trim, pins & WinRT OCR |
| Multi-Window & Default Associations | Same-folder reuse & system defaults | Same-folder reuse & non-admin HKCU registry |
| In-App Update Check & Hot Update | GitHub Releases check & one-click upgrade | Auto/manual check, download, replace & restart |

<a id="4k-60fps-zero-copy-benchmark"></a>

## 4K 60fps Zero-Copy Benchmark

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/perf-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="assets/perf-light.svg" />
  <img src="assets/perf-dark.svg" width="900" alt="4K 59.94fps H.264 High Profile playback benchmark comparison" />
</picture>

</div>

| Version & Pipeline | Texture Handle | Measured FPS | P50 / P95 Frame Time | `>28ms` Drops | Notes |
| :--- | :---: | :---: | :---: | :---: | :--- |
| `v1.11.14` · `QVideoSink` software | `NoHandle` | ~50–52 fps | — | Visible drops | 33 MB/frame GPU→CPU readback (`map 2.27ms + toImage 9.12ms`) |
| **`v1.11.15` · `QVideoWidget` D3D11** | **`RhiTextureHandle`** | **61.79 fps** | **16.54 / 18.29 ms** | **0** | Zero-copy GPU presentation; fallback on transform/capture |

<sub>Measured on Windows 11 with a `3840×2160` 59.94fps H.264 High Profile sample (`enable_frosted_glass=True`, `QT_QPA_PLATFORM=windows`, 80-frame / 1.28s window). Actual FPS depends on GPU driver D3D11VA hardware decode support.</sub>

<a id="dual-platform-architecture"></a>

## Dual-Platform Architecture

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/architecture-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="assets/architecture-light.svg" />
  <img src="assets/architecture-dark.svg" width="900" alt="WhiteSee dual-platform native architecture and README auto-sync pipeline" />
</picture>

</div>

| Path | Description |
| :--- | :--- |
| [`macos/`](../macos/) | Native macOS client (Swift 5 / AppKit / SwiftUI / AVFoundation, macOS 15+) |
| [`windows/`](../windows/) | Native Windows client (Python 3.12 / PySide6 / Qt6 / `QVideoWidget` / PyAV / WinRT OCR) |
| [`scripts/sync_readme.py`](../scripts/sync_readme.py) | Zero-dependency sync script updating Chinese `README.md` and dual-theme SVGs |
| [`.github/workflows/release.yml`](../.github/workflows/release.yml) | Dual-platform build and GitHub Release workflow |
| [`.github/workflows/sync-readme.yml`](../.github/workflows/sync-readme.yml) | Automated README & SVG sync workflow on `main` |

---

<a id="supported-formats"></a>

<details>
<summary><strong>Supported Formats (47+ images · 21 videos)</strong></summary>

<br />

| Category | Count | Extensions |
| :--- | :---: | :--- |
| Raster & Animated | 20 | `APNG` · `BMP` · `CUR` · `DIB` · `GIF` · `ICO` · `JFIF` · `JPE` · `JPEG` · `JPG` · `PBM` · `PGM` · `PNG` · `PNM` · `PPM` · `QOI` · `TGA` · `TIF` · `TIFF` · `WEBP` |
| Vector | 2 | `SVG` · `SVGZ` |
| HDR / High-Efficiency | 3 | `AVIF` · `HEIC` · `HEIF` |
| Design Sources | 2 | `PSB` · `PSD` |
| Camera RAW | 20 | `3FR` · `ARW` · `CR2` · `CR3` · `DCR` · `DNG` · `ERF` · `IIQ` · `KDC` · `MRW` · `NEF` · `NRW` · `ORF` · `PEF` · `RAF` · `RW2` · `SR2` · `SRF` · `SRW` · `X3F` |
| Video | 21 | `3G2` · `3GP` · `ASF` · `AVI` · `F4V` · `FLV` · `M2TS` · `M4V` · `MKV` · `MOV` · `MP4` · `MPEG` · `MPG` · `MTS` · `OGV` · `RM` · `RMVB` · `TS` · `VOB` · `WEBM` · `WMV` |

Also supports paired Apple Live Photos (`HEIC/JPG + MOV`).

</details>

<details>
<summary><strong>Keyboard Shortcuts</strong></summary>

<br />

| Shortcut | Action |
| :--- | :--- |
| `←` / `→` or `A` / `D` | Previous / next file |
| `Scroll` / Middle-drag | Smooth zoom (or navigate) / pan |
| `Double-click` | Toggle fullscreen (configurable to smart zoom / `1:1`) |
| `Space` / `[` `]` / `Shift+←/→` | Play/pause / frame step / seek |
| `1` / `0` / `F` / `Tab` | Actual `1:1` / fit window / fullscreen / pin toolbar |
| `C` / `Enter` / `Esc` | Crop & trim / apply crop / cancel or exit fullscreen |
| `L` / `R` / `H` / `V` / `Ctrl+Z` | Rotate left/right / flip H/V / undo |
| `Ctrl+S` / `Ctrl+Shift+S` | Save copy or convert / batch convert & resize |
| `P` / `O` / `I` / `T` / `G` | Pin / offline OCR / EXIF & histogram / filmstrip / grid gallery |
| `Delete` / `,` | Move to Trash / open Preferences |

</details>

<details>
<summary><strong>Build from Source</strong></summary>

<br />

#### macOS (`macos/`)
```sh
cd macos
zsh build.sh
python3 Tools/run_selftest.py
python3 Tools/test_upgrade.py
python3 Tools/make_release.py dist
python3 Tools/verify_release.py dist
```

#### Windows (`windows/`)
```powershell
cd windows
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
.\.venv\Scripts\python.exe main.py
```

#### README Sync & Release Tag
```sh
python scripts/sync_readme.py
python scripts/sync_readme.py --check
git tag v1.11.27 && git push origin v1.11.27
```

</details>

---

<div align="center">

### Star History

<a href="https://star-history.com/#Baicaioo1/WhiteSee&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=Baicaioo1/WhiteSee&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=Baicaioo1/WhiteSee&type=Date" />
    <img alt="WhiteSee Star History Chart" src="https://api.star-history.com/svg?repos=Baicaioo1/WhiteSee&type=Date" width="760" />
  </picture>
</a>

<br /><br />

<sub>Released under the <a href="../LICENSE">MIT License</a> · Issues and feedback welcome on <a href="https://github.com/Baicaioo1/WhiteSee/issues">GitHub Issues</a></sub>

</div>
