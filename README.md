<div align="center">

<img src="windows/assets/app_icon_256.png" alt="WhiteSee" width="72" height="72" />

# WhiteSee

极简毛玻璃看图、实况照片与 4K 60fps 硬件视频浏览软件

<!-- AUTO:BADGES:START -->
<p>
  <a href="https://github.com/Baicaioo1/WhiteSee/releases/tag/v1.11.30"><img src="https://img.shields.io/badge/release-v1.11.30-0A84FF?style=flat-square&labelColor=18181B" alt="Release v1.11.30" /></a>
  <img src="https://img.shields.io/badge/platform-macOS%2015%2B%20%7C%20Windows%2010%2F11-27272A?style=flat-square&labelColor=18181B" alt="Platform" />
  <a href="https://github.com/Baicaioo1/WhiteSee/actions"><img src="https://img.shields.io/github/actions/workflow/status/Baicaioo1/WhiteSee/release.yml?branch=main&style=flat-square&label=CI&labelColor=18181B" alt="CI Status" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-27272A?style=flat-square&labelColor=18181B" alt="MIT License" /></a>
</p>
<!-- AUTO:BADGES:END -->

[下载](#download) · [特性](#features) · [更新日志](CHANGELOG.md) · [English](docs/README.en.md)

<br />

<img src="docs/assets/preview.png" width="860" alt="WhiteSee 主看图界面" />

</div>

<a id="download"></a>

## 下载

<!-- AUTO:DOWNLOADS:START -->
| 平台 | 安装包 | 版本与要求 |
| :--- | :--- | :--- |
| **macOS** | [PKG](https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.30/WhiteSee-1.11.30-macOS-Universal.pkg) · [DMG](https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.30/WhiteSee-1.11.30-macOS-Universal.dmg) | macOS 15+ · Apple Silicon / Intel |
| **Windows** | [Setup](https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.30/WhiteSee-1.11.30-Windows-x64-Setup.exe) · [Portable](https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.30/WhiteSee-1.11.30-Windows-x64-Portable.zip) | Windows 10/11 (x64) |

<sub>当前版本：`v1.11.30` · 全部版本：[GitHub Releases](https://github.com/Baicaioo1/WhiteSee/releases)</sub>
<!-- AUTO:DOWNLOADS:END -->

<a id="features"></a>

## 特性

- **双端原生实现** — macOS 采用 Swift / AppKit，Windows 采用 PySide6 / Qt6，统一黑曜石毛玻璃语言与边沿自动隐藏交互。
- **4K 60fps 零拷贝播放** — Windows D3D11 `QRhi` 与 macOS AVFoundation 硬件解码直出，搭配 16 格高清进度条缩略图与逐帧步进。
- **A/B 对比选片** — 支持左右平铺与叠放滑块卷帘对照，自适应比例并支持同步缩放、音轨切换与快速淘汰。
- **实况与全格式兼容** — 覆盖 47+ 图片（含 RAW / PSD / HEIC / AVIF）与 21 种视频及 Apple 实况配对，内置格式转换。
- **裁剪、贴图与离线 OCR** — 8 手柄裁剪、去透明边、桌面贴图、EXIF / 直方图与本机离线文字识别。
- **应用内更新** — 自动检测新版、校验安装包完整性并一键拉起升级流程。

<!-- AUTO:WHATS_NEW:START -->
<details>
<summary><strong>最新更新 · v1.11.30（Build 52）</strong></summary>

- **优化竖屏与窄窗视频播放空间占比**：
  - **消除多层底栏叠加**：macOS 取消视频播放时的停靠式独立控制栏，统一改为画面底部悬浮胶囊（竖屏视频同时收起底栏，释放更多垂直画面）；Windows 纯视频播放时自动隐藏底部 22 键图片工具栏。
  - **超薄紧凑播放栏（`38px`）**：当为竖屏视频（`高 > 宽`）或窗口宽度 `< 780px` 时自动切换单行紧凑布局，仅保留播放/暂停、细进度条（拖动时临时展开胶片预览条）、精简时间 `mm:ss/mm:ss`、音量图标（点击弹出迷你音量条）与 `···` 更多菜单（收纳跳秒/逐帧、倍速、截帧、转换及常用入口）。
  - **播放自动隐藏与设置项**：双端新增「播放视频时自动隐藏控制栏」开关（默认开启），播放中鼠标静止 1.8 秒或移出窗口后平滑淡出，暂停/移入/拖动进度条或打开菜单立即浮现（按 `Tab` 可临时锁定）。
  - **顶栏瘦身与放宽 macOS 最小窗口宽度**：竖屏视频或窄窗下顶栏收薄至 `36~40px` 并去重视频截帧/转换按钮，保留完整顶栏拖拽与省略文件名；macOS 最小窗口宽度由 `800pt` 放宽至 `420pt`（`420×500`），可紧贴 9:16 竖屏视频观看。
- **回归测试与双端同步**：macOS 隔离自检扩充至 **310** 项，Windows 新增 `TestPortraitVideoChrome` 回归用例。

完整记录见 [CHANGELOG.md](CHANGELOG.md)。
</details>
<!-- AUTO:WHATS_NEW:END -->

<details>
<summary><strong>支持格式</strong></summary>

<!-- AUTO:FORMATS:START -->
> 由 `scripts/sync_readme.py` 自动从 `windows/picview/core/folder_scanner.py` 提取：**共 47 种图片扩展名 + 21 种视频扩展名**（另支持 Apple 配对实况 `HEIC/JPG + MOV` 与动图）。

| 分类 | 数量 | 支持扩展名 |
| :--- | :---: | :--- |
| 常见位图与动画 | 20 | `APNG` · `BMP` · `CUR` · `DIB` · `GIF` · `ICO` · `JFIF` · `JPE` · `JPEG` · `JPG` · `PBM` · `PGM` · `PNG` · `PNM` · `PPM` · `QOI` · `TGA` · `TIF` · `TIFF` · `WEBP` |
| 矢量图形 | 2 | `SVG` · `SVGZ` |
| 高效 HDR 图片 | 3 | `AVIF` · `HEIC` · `HEIF` |
| 设计源文件 | 2 | `PSB` · `PSD` |
| 相机 RAW | 20 | `3FR` · `ARW` · `CR2` · `CR3` · `DCR` · `DNG` · `ERF` · `IIQ` · `KDC` · `MRW` · `NEF` · `NRW` · `ORF` · `PEF` · `RAF` · `RW2` · `SR2` · `SRF` · `SRW` · `X3F` |
| 主流与兼容视频 | 21 | `3G2` · `3GP` · `ASF` · `AVI` · `F4V` · `FLV` · `M2TS` · `M4V` · `MKV` · `MOV` · `MP4` · `MPEG` · `MPG` · `MTS` · `OGV` · `RM` · `RMVB` · `TS` · `VOB` · `WEBM` · `WMV` |
<!-- AUTO:FORMATS:END -->

</details>

<details>
<summary><strong>4K 60fps 硬件性能实测</strong></summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/perf-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/perf-light.svg" />
    <img src="docs/assets/perf-dark.svg" width="840" alt="4K 59.94fps 播放实测" />
  </picture>
</p>

| 渲染路径 | 实测帧率 | P50 / P95 间隔 | `>28ms` 掉帧 |
| :--- | :---: | :---: | :---: |
| `QVideoSink` 软件画布（`v1.11.14`） | ~50–52 fps | — | 偶发明显掉帧 |
| **`QVideoWidget` D3D11（`v1.11.15+`）** | **61.79 fps** | **16.54 / 18.29 ms** | **0 次** |

<sub>测试环境：Windows 11、`3840×2160` 59.94fps H.264 High Profile、开启毛玻璃。</sub>

</details>

<details>
<summary><strong>快捷键</strong></summary>

| 快捷键 | 功能 |
| :--- | :--- |
| `←` / `→` 或 `A` / `D` | 上一张 / 下一张 |
| `滚轮` / `中键拖动` | 缩放（或翻页）/ 平移大图 |
| `B` / `Space` / `[` `]` | A/B 对比 / 播控 / 逐帧步进 |
| `1` / `0` / `F` / `Tab` | `1:1` / 适应窗口 / 全屏 / 固定工具栏 |
| `C` / `P` / `O` / `I` / `G` | 裁剪 / 贴图 / 离线 OCR / 直方图 / 网格画廊 |
| `Ctrl+S` / `Delete` / `,` | 导出转换 / 移至废纸篓 / 偏好设置 |

</details>

<details>
<summary><strong>首次运行与权限说明</strong></summary>

- **macOS**：当前为未公证临时签名版本，首次打开若拦截请在「系统设置 → 隐私与安全性」点击「仍要打开」。按引导授予文件夹访问许可即可。
- **Windows**：`Setup.exe` 免管理员安装并自动注册当前用户关联；便携版运行内置 `关联默认看图软件.bat` 即可。

</details>

<details>
<summary><strong>架构与源码构建</strong></summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/architecture-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/architecture-light.svg" />
    <img src="docs/assets/architecture-dark.svg" width="840" alt="WhiteSee 双端架构" />
  </picture>
</p>

```sh
# macOS（需 Xcode）
cd macos && ./upload_release.sh

# Windows（Python 3.12+，详见 windows/README.md）
cd windows && python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt pyinstaller
.\.venv\Scripts\python.exe -m PyInstaller --noconfirm WhiteSee.spec --distpath dist
```

<!-- AUTO:RELEASE_CMD:START -->
```sh
git tag v1.11.30
git push origin v1.11.30
```
<!-- AUTO:RELEASE_CMD:END -->

</details>

<br />

<div align="center">

<sub>[WhitePin](https://github.com/Baicaioo1/WhitePin) · [WhiteSee](https://github.com/Baicaioo1/WhiteSee) · [WhiteDesk](https://github.com/Baicaioo1/WhiteDesk) · [WhitePaste](https://github.com/Baicaioo1/WhitePaste)</sub><br />
<sub>MIT License © 2026 Baicaioo1</sub>

</div>
