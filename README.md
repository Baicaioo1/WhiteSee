<div align="center">

<img src="windows/assets/app_icon_256.png" alt="WhiteSee" width="72" height="72" />

# WhiteSee

极简毛玻璃看图、实况照片与 4K 60fps 硬件视频浏览软件

<!-- AUTO:BADGES:START -->
<p>
  <a href="https://github.com/Baicaioo1/WhiteSee/releases/tag/v1.11.29"><img src="https://img.shields.io/badge/release-v1.11.29-0A84FF?style=flat-square&labelColor=18181B" alt="Release v1.11.29" /></a>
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
| **macOS** | [PKG](https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.29/WhiteSee-1.11.29-macOS-Universal.pkg) · [DMG](https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.29/WhiteSee-1.11.29-macOS-Universal.dmg) | macOS 15+ · Apple Silicon / Intel |
| **Windows** | [Setup](https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.29/WhiteSee-1.11.29-Windows-x64-Setup.exe) · [Portable](https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.29/WhiteSee-1.11.29-Windows-x64-Portable.zip) | Windows 10/11 (x64) |

<sub>当前版本：`v1.11.29` · 全部版本：[GitHub Releases](https://github.com/Baicaioo1/WhiteSee/releases)</sub>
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
<summary><strong>最新更新 · v1.11.29（Build 51）</strong></summary>

- **跨平台转码引擎加固与详细参数面板**：新增 MKV / WebM 容器目标与完整视频转码参数（编码器、分辨率、帧率、质量/码率、速度档位、音频模式/码率、时间片段裁切、faststart 及 SDR 8-bit 兼容选项）；macOS 升级 FFmpeg（`-fflags +genpts+discardcorrupt`、动态超时、实时进度、多级降级）与无死锁原生双队列管线，Windows 重写 PyAV 合理时基单调 PTS、音频 EOF flush、坏包容错与编码器回退链；双端启用 `.whitesee-tc-*` 原子临时文件、输出时长完整性失败封闭校验（`>= 90%`）、长视频 GIF 全程导出（不静默截断）及真正可取消转码。
- **窗口拖拽改为仅限顶栏响应**：双端移除照片画布内拖动移动窗口的行为，避免与缩放平移、文字划选及对比操作冲突；macOS 迁移旧版 `dragAction == "window"` 设置至 `"pan"`，并在标准顶栏、紧凑顶栏与 A/B 对比顶栏提供原生窗口拖动与双击缩放；Windows 断开画布窗口拖动并保留顶栏原生拖动。
- **图片文字默认自动识别与原地划选复制**：macOS 降低 Vision 最小字号阈值（`minimumTextHeight = 0.0`）、启用多语言自动检测（中/英/日/韩）并新增右键「复制当前行文字」与「复制全部识别文字」；Windows 默认开启防抖后台自动 OCR（带代际守卫与即时缓存复用），支持画布内无边框原地划选、双击选整行、`Shift+点击` 扩选、`Ctrl+A`/`Ctrl+C`/`Esc` 快捷键及右键复制。
- **回归测试与双端同步**：macOS 隔离自检扩充至 **305** 项，Windows 单元测试扩充至 **13** 项全部通过。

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
git tag v1.11.29
git push origin v1.11.29
```
<!-- AUTO:RELEASE_CMD:END -->

</details>

<br />

<div align="center">

<sub>[WhitePin](https://github.com/Baicaioo1/WhitePin) · [WhiteSee](https://github.com/Baicaioo1/WhiteSee) · [WhiteDesk](https://github.com/Baicaioo1/WhiteDesk) · [WhitePaste](https://github.com/Baicaioo1/WhitePaste)</sub><br />
<sub>MIT License © 2026 Baicaioo1</sub>

</div>
