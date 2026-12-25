<div align="center">

<br />

<img src="windows/assets/app_icon_256.png" width="88" height="88" alt="WhiteSee Logo" />

# WhiteSee

**兼顾极简毛玻璃美学与 4K 60fps 硬件流畅体验的跨平台原生看图与实况/视频浏览软件**

**简体中文（当前）** | [English](docs/README.en.md)

<!-- AUTO:BADGES:START -->
[![Version](https://img.shields.io/badge/version-v1.11.27-38BDF8?style=flat-square&labelColor=0F172A)](CHANGELOG.md)
[![Build](https://img.shields.io/badge/build-49-64748B?style=flat-square&labelColor=0F172A)](macos/Info.plist)
[![Platforms](https://img.shields.io/badge/platform-macOS%2015%2B%20%7C%20Windows%2010%2F11-2563EB?style=flat-square&labelColor=0F172A)](#直接下载)
[![Formats](https://img.shields.io/badge/formats-47%2B%20img%20%C2%B7%2021%20vid-0EA5E9?style=flat-square&labelColor=0F172A)](#支持格式全清单)
[![Video](https://img.shields.io/badge/4K60-D3D11%20QRhi%20Zero--Copy-10B981?style=flat-square&labelColor=0F172A)](#4k-60fps-零拷贝性能实测)
[![Releases](https://img.shields.io/github/downloads/Baicaioo1/WhiteSee/total?label=downloads&style=flat-square&color=F59E0B&labelColor=0F172A)](https://github.com/Baicaioo1/WhiteSee/releases)
[![License](https://img.shields.io/badge/license-MIT-64748B?style=flat-square&labelColor=0F172A)](LICENSE)
<!-- AUTO:BADGES:END -->

<br />

**[直接下载](#直接下载)** &nbsp;·&nbsp; **[最新更新](#最新更新)** &nbsp;·&nbsp; **[界面导览](#界面与功能导览)** &nbsp;·&nbsp; **[4K60 实测](#4k-60fps-零拷贝性能实测)** &nbsp;·&nbsp; **[双端架构](#双端原生架构)** &nbsp;·&nbsp; **[更新日志](CHANGELOG.md)**

<br />

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/hero-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/hero-light.svg" />
  <img src="docs/assets/hero-dark.svg" width="900" alt="WhiteSee 跨平台极简毛玻璃看图与 4K60 视频浏览" />
</picture>

</div>

<br />

> 桌面看图不该在「颜值」与「性能」之间二选一，也不该把图片、实况照片与视频拆成三款软件。
>
> **WhiteSee** 采用 **macOS 原生 Swift** 与 **Windows 原生 PySide6 / Qt6** 双端独立实现，统一「蓝山摄影卡片」视觉标识、深黑曜石毛玻璃语言与极简交互，支持 **4K 59.94fps 零拷贝硬件视频直出**、**16 格高清进度条缩略图预览**、**格式全能转换**与**应用内热更新**。

<br />

## 直接下载

<!-- AUTO:DOWNLOADS:START -->
<table>
  <thead>
    <tr>
      <th align="left">系统平台</th>
      <th align="left">系统要求</th>
      <th align="left">直接下载（当前最新 v1.11.27）</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td><strong>Windows</strong></td>
      <td>Windows 10 / 11 (x64)</td>
      <td>
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.27/WhiteSee-1.11.27-Windows-x64-Setup.exe"><img src="https://img.shields.io/badge/Setup-x64-2B7DA3?style=flat-square&labelColor=0F172A&logo=data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0id2hpdGUiPjxwYXRoIGQ9Ik0wIDMuNDQ5TDkuNzUgMi4xdjkuNDUxSDBtMTAuOTQ5LTkuNjAyTDI0IDB2MTEuNEgxMC45NDlNMCAxMi42aDkuNzV2OS40NTFMMCAyMC42OTlNMTAuOTQ5IDEyLjZIMjRWMjRsLTEyLjktMS44MDEiLz48L3N2Zz4=" height="26" alt="Windows Setup x64"></a>&nbsp;
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.27/WhiteSee-1.11.27-Windows-x64-Portable.zip"><img src="https://img.shields.io/badge/Portable-x64-559EC4?style=flat-square&labelColor=0F172A&logo=data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0id2hpdGUiPjxwYXRoIGQ9Ik0wIDMuNDQ5TDkuNzUgMi4xdjkuNDUxSDBtMTAuOTQ5LTkuNjAyTDI0IDB2MTEuNEgxMC45NDlNMCAxMi42aDkuNzV2OS40NTFMMCAyMC42OTlNMTAuOTQ5IDEyLjZIMjRWMjRsLTEyLjktMS44MDEiLz48L3N2Zz4=" height="26" alt="Windows Portable x64"></a>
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
<!-- AUTO:DOWNLOADS:END -->

- **Windows（64 位）**：推荐 **Setup x64（`.exe` 直装版）**，免管理员权限自动创建快捷方式与右键「打开方式」；免安装用户可选 **Portable x64**，内置 `关联默认看图软件.bat` 一键注册当前用户关联。
- **macOS（15+ 通用版）**：**DMG** 与 **PKG** 均同时支持 Apple 芯片与 Intel Mac。当前为未公证的内部测试临时签名版本，首次打开如遇安全拦截，可在「系统设置 → 隐私与安全性」点击「仍要打开」。

> 更多历史版本与完整说明见 [GitHub Releases](https://github.com/Baicaioo1/WhiteSee/releases)。

## 最新更新

<!-- AUTO:WHATS_NEW:START -->
### v1.11.27（当前版本 · Build 49）

- **优化 macOS 端缩略图滑动流畅度（单图底栏与 A/B 对比选片条共用）**：
  - [ThumbnailStripView.swift](macos/Sources/ThumbnailStripView.swift)：引入 `ThumbnailScrollController`（父视图 `@State` 持有、仅 `ThumbnailSliderBar` 订阅）与 `ThumbnailScrollBridge` 直驱底层 `NSScrollView`，消除每帧滚动触发整个 `LazyHStack` 重建与 `Array(items.enumerated())` 开销；`ThumbnailLoader` 接入 `withTaskCancellationHandler` + `CancelBox` 即时取消离屏排队解码；滚轮回调同步直驱滚动并移除滑块冗余隐式动画。
  - [ViewerViews.swift](macos/Sources/ViewerViews.swift) 与 [ImageEngine.swift](macos/Sources/ImageEngine.swift)：`ThumbnailCell` 同步命中内存缓存避免占位闪烁并仅在选中/悬停时绘制阴影；静态初始化缩略图缓存上限至 `600` 张 / `96 MB`，小视频缩略图关键帧时间容差放宽为 `.positiveInfinity`。
- **新增 macOS `.pkg` 下载更新后删除提示**：
  - [UpdateChecker.swift](macos/Sources/UpdateChecker.swift)：在「安装包已就绪」（`.readyToInstall`）界面新增一键 **「删除安装包」** 按钮（删除后展示 `.packageDeleted` 提示），并在升级重启与版本检查时保留应用更新缓存目录内已过期/当前版本的 `.pkg`（自动清理 `.part` 等临时文件），于 `.whatsNew` 与 `.upToDate` 弹出 **删除提示卡片**（支持「删除安装包」「在访达中显示」「暂保留」）。
- **回归验证与双端同步**：[SelfTest.swift](macos/Sources/SelfTest.swift) 补充 `ThumbnailLoader` 取消即时返回与残留 `.pkg` 检测/删除回归检查（总计 **288** 项通过，无新增警告）；同步 Windows 端至 `v1.11.27`。

<details>
<summary>展开查看近 4 个版本更新记录（完整日志见 CHANGELOG.md）</summary>

#### v1.11.26

- **修复 macOS 端缩略图出现两条滑块的问题**：
  - [ThumbnailStripView.swift](macos/Sources/ThumbnailStripView.swift) 将共享缩略图列表（单图底栏与 A/B 对比选片条）由 `ScrollView(.horizontal)` + `.scrollIndicators(.hidden)` 改为 `ScrollView(.horizontal, showsIndicators: false)` + `.scrollIndicators(.never)`，彻底禁止外接鼠标或 legacy 滚动条策略（`preferredScrollerStyle == 0`）下生成系统原生 `NSScroller`（`17pt`）。
  - [SelfTest.swift](macos/Sources/SelfTest.swift) 补充视图层级回归检查，校验 `NSScrollView` 确实存在且不包含任何原生 `NSScroller`（总计 **285** 项通过，未引入新警告）。
- **双端版本同步**：同步 Windows 端至 `v1.11.26` 保持双端版本号与热更新元数据一致。

#### v1.11.25

- **重构 macOS 应用内更新为 `.pkg` 原生安装器引导流程**：
  - 移除易受系统权限与后台生命周期影响的应用内静默替换、管理员提权脚本与自动重启逻辑；保留高速 4 路加速下载与 SHA-256 缓存复用，新增 `.pkg` 完整性校验（`xar!` 文件头与最小体积校验）及隔离属性清理。
  - 下载完成后自动拉起系统原生「安装器」（`Installer.app`），并在更新弹窗提供 **「打开安装器 (.pkg)」**、**「在访达中显示」** 与 **「退出 WhiteSee」** 按钮，确保升级可控且结果明确。
- **优化双端单图与 A/B 对比窗口尺寸隔离及自适应约束**：
  - **macOS**：移除旧版 `setFrameAutosaveName` 自动保存绑定（摆脱被历史放大窗口污染的 `NSWindow Frame YinglanViewer`），改用独立 `savedNormalWindowFrame` 键（默认 `1080×720`）；退出对比或关闭窗口时仅保存对比前正常窗口尺寸。
  - **Windows**：默认窗口尺寸统一为 `1080×720`（初始化按可用屏幕 `90%` 钳制）；对比期间拦截单图自适应并锚定 `_pre_compare_geometry`，关闭窗口时仅保存对比前尺寸。
  - **双端对比几何算法收敛**：限制宽高比在 `0.45...2.4`，按屏幕可见区与基础窗口比例受控缩放（`sideBySide` 上限 `min(visibleW * 0.86, max(baseW * 1.65, 1360))`，`overlaySlider` 上限 `min(visibleW * 0.80, max(baseW * 1.15, 1120))`，高度上限 `visibleH * 0.82`），并增加异步适应会话 ID 守卫防止过期回调覆盖。
  - **回归校验**：macOS `SelfTest` 284 项通过（覆盖 `.pkg` 校验、小屏钳制、对比不漂移与退出恢复原窗口尺寸），Windows 全部 31 个 Python 文件通过语法与尺寸约束静态校验。

#### v1.11.24

- **新增 A/B 图片与视频对比模式（快捷键 `B` / 工具栏 / 缩略图右键）**：
  - 双端支持摄影选片级 A/B 对比，提供 **方式一：左右平铺** 与 **方式二：叠放滑块（卷帘对照）**；打开及切换模式时**窗口自适应媒体比例缩放**，退出自动恢复原尺寸与位置。
  - 支持同步缩放/平移、`A↔B` 互换、外部选片、废纸篓快速淘汰及底部缩略图选片条（`选 A / 选 B`）；任一侧为视频或实况时自动启用同步视频控制条（播控、逐帧 `[` / `]`、倍速与音轨切换：仅 A / 仅 B / 静音）。
- **移除最底栏窗口内拖拽调高冲突**：
  - **macOS**：移除停靠与浮层模式下的底部拖动分隔线（`barDivider(.bottom)`），底部状态栏高度改为仅在设置页滑块中调整，彻底避免遮挡缩略图滑块。
  - **Windows**：抬升底部缩略图条底边距，并在 `WM_NCHITTEST` 中当缩略图条或对比视图可见时收窄底边缩放热区（`4 * dpr`），防止抓取滑块误触窗口缩放。
- **缩略图滑块按住拖动微放大动画与滚轮设置**：
  - 双端新增自定义水平缩略图滑块（按比例显示滑块宽度、轨道点击跳转、相对锚点拖动）；悬停微抬、**按住拖动平滑弹性放大至 `8.5pt/px`、水平微扩 `+6` 并带强调色微发光**，拖动期间锁定自动隐藏栏。
  - 双端设置页新增 **「在缩略图区域使用鼠标滚轮前后滚动缩略图」** 开关（默认开启；关闭时阻止垂直滚轮穿透缩放主图）。
- **双端稳定性与崩溃率专项修复**：
  - **macOS**：并发排空更新器 `stdout`/`stderr` 防 64KB 管道死锁、移除远端 tag 强解包 `URL(string:)!`；`.sketch` `unzip` 增 `nullDevice`/`-P ""`/15s 超时防队列阻塞；`videoToGIF` 限边 `<= 1280` 并流式写盘防内存飙升；`ThumbnailLoader` 有界并发队列替代裸 `Task.detached`；修复导出重复应用 `edits`、多窗口视频右键错删、`FolderWatcher` FD 竞态泄漏与设置窗释放泄漏；钳制 `backingScaleFactor` 与极端视频元数据防除零/`Int` 溢出（`SelfTest` 287 项全部通过）。
  - **Windows**：新增 `retire_qthread` 安全退场并修复 `UpdateDialog`/`ExportDialog`/`PicViewMainWindow` 的 `QThread` 销毁崩溃与 `processEvents()` 重入；接入 `crash.log`（1MB 轮转）、`faulthandler` 与全局 `excepthook`；补齐 64 位 `ctypes` `argtypes`/`restype` 与 `msg.lParam` 守卫；修复 `_delete_reg_tree` 死循环与置顶切换后热键失效；移除 `_LIVE_ENGINES` 全局图标泄漏并新增 `QMovie`/缩略图/撤销栈内存上限。

#### v1.11.23

- **彻底修复 macOS 应用内更新输入密码退出后仍为旧版的问题**：
  - 重构 [UpdateChecker.swift](macos/Sources/UpdateChecker.swift) 为两阶段更新：**阶段 1** 在退出前同步执行原子替换（`osascript` 同步调用 `/bin/sh`，移除会被 macOS `authtrampoline` 立即终止的后台 `nohup ... &`），替换后自动 `chown -R` 移交当前用户所有权（后续升级无需再输密码）；**阶段 2** 直接从磁盘读取 `Contents/Info.plist` 确认新版本已落盘后，再通过 `Darwin.posix_spawn(POSIX_SPAWN_SETSID)` 启动独立用户会话重启脚本并退出；若授权取消或替换未生效则保留缓存包并打开系统安装器，绝不误退回旧版。
  - 修复 `v1.11.22` 中 `buildDirectSwapScript` / `buildAdminInstallScript` 在 `CACHE_DIR` 定义前就展开 `LOG_DIR="$(dirname "$CACHE_DIR")"` 导致在 `cwd=/` 只读根目录写日志报错中止的顺序缺陷，并为管理员日志补充 `EXIT trap` 所有权移交。
  - 在 [SelfTest.swift](macos/Sources/SelfTest.swift) 补充回归测试：校验提权命令不含 `nohup`/`&`、`CACHE_DIR=` 先于 `LOG_DIR=`、`/bin/sh -n` 语法校验，并在 `cwd=/` 下真实执行 `buildDirectSwapScript` 验证磁盘版本更新与缓存清理（总计 277 项通过）。
- **双端版本同步**：同步 Windows 端至 `v1.11.23` 保持双端版本号与热更新元数据一致。

→ [查看完整更新日志 CHANGELOG.md](CHANGELOG.md) · [前往全部 Releases](https://github.com/Baicaioo1/WhiteSee/releases)
</details>
<!-- AUTO:WHATS_NEW:END -->

## 界面与功能导览

<div align="center">

<img src="docs/assets/screenshots/viewer-photo.webp" width="900" alt="WhiteSee 毛玻璃主看图界面：底部缩略图胶片条与右侧 EXIF / 直方图信息栏" />

<sub>**沉浸式看图主界面** — 亚克力毛玻璃浮层工具栏、可拖拽调宽底部缩略图胶片条，右侧停靠 EXIF 参数与 256 阶平滑 RGB 直方图。</sub>

<br /><br />

<img src="docs/assets/screenshots/video-scrubber.webp" width="900" alt="WhiteSee 视频硬件播放界面：16 格高清进度条缩略图轨道、悬停预览浮窗与音量控制" />

<sub>**4K60 硬件视频与苹果相册风进度条** — 16 格高清胶片缩略图轨道、悬停/拖拽顶部实时置顶预览浮窗、音量持久化记忆、`[ / ]` 按帧步进与一键截帧。</sub>

<br /><br />

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/assets/screenshots/welcome.webp" width="430" alt="WhiteSee 极简欢迎页" /><br />
      <sub><strong>极简无边框欢迎页</strong><br />突出唯一「打开图片」主入口，支持快速打开文件夹、格式关联与最近打开记录开关。</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/assets/screenshots/settings.webp" width="430" alt="WhiteSee 双栏偏好设置" /><br />
      <sub><strong>双端统一双栏偏好设置</strong><br />左侧大类导航、右侧详情面板，覆盖毛玻璃外观、自动隐藏工具栏、多窗口策略、格式关联与热更新。</sub>
    </td>
  </tr>
</table>

</div>

## 核心亮点

| 能力模块 | macOS（Swift / AppKit） | Windows（PySide6 / Qt6） |
| :--- | :---: | :---: |
| 极简毛玻璃界面 & 工具栏自动隐藏 | 原生高通透毛玻璃 + 边沿动画唤起 | DWM Acrylic + 栏内模糊 + PotPlayer 风隐藏 |
| 流畅缩放与防毛边渲染 | 原生 CoreGraphics 高精度渲染 | 60fps 平滑缩放 + Mipmap 抗锯齿金字塔 |
| 4K 60fps 视频播放 | AVFoundation 硬件解码 | `QVideoWidget` + D3D11 `QRhi` 零拷贝直出 |
| 16 格高清进度条缩略图 & 音量控制 | 高分插值预览 + 音量持久化 | PyAV `BICUBIC` 16 格条带 + 置顶预览浮窗 |
| 实况照片（Live Photo）& 21 格式兼容 | `VideoCompatibilityBridge` 自动转码 | PyAV 自动重封装 / 转码兜底 |
| 图片 / 视频 / 实况全能转换 | 单图/批量、GIF、MP4/MOV、帧图与实况组 | 同等支持，另含图片生成 MP4 短视频 |
| 裁剪、桌面贴图、便签与离线识字 | 8 手柄裁剪、去透明边、贴图与系统能力 | 8 手柄裁剪、去透明边、贴图/便签、WinRT OCR |
| 多窗口打开策略 & 全格式关联 | 同目录复用 / 不同目录新开、默认应用设置 | 同目录复用 / 不同目录新开、HKCU 无提权关联 |
| 应用内检查更新与热更新 | GitHub Releases 检测、日志与一键升级 | 自动/手动检测、静默开关、下载替换重启 |

## 4K 60fps 零拷贝性能实测

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/perf-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/perf-light.svg" />
  <img src="docs/assets/perf-dark.svg" width="900" alt="4K 59.94fps H.264 High Profile 播放实测对比" />
</picture>

</div>

| 版本与渲染路径 | 纹理句柄 | 实测帧率 | P50 / P95 间隔 | `>28ms` 掉帧 | 说明 |
| :--- | :---: | :---: | :---: | :---: | :--- |
| `v1.11.14` · `QVideoSink` 软件画布 | `NoHandle` | ~50–52 fps | — | 偶发明显掉帧 | 每帧 GPU→CPU 回读 33MB（`map 2.27ms + toImage 9.12ms`） |
| **`v1.11.15` · `QVideoWidget` D3D11** | **`RhiTextureHandle`** | **61.79 fps** | **16.54 / 18.29 ms** | **0 次** | 显存直出零拷贝呈现；截帧/旋转/缩放/直方图按需回退 |

<sub>测试条件：Windows 11、`3840×2160` 59.94fps H.264 High Profile、`enable_frosted_glass=True`、`QT_QPA_PLATFORM=windows` 真实窗口循环实测（80 帧 / 1.28s 采样窗口）。实际流畅度仍取决于测试机显卡驱动对对应编码的 D3D11VA 硬解支持。</sub>

## 双端原生架构

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/architecture-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/architecture-light.svg" />
  <img src="docs/assets/architecture-dark.svg" width="900" alt="WhiteSee 双端原生架构与 README 自动同步管线" />
</picture>

</div>

| 路径 | 说明 |
| :--- | :--- |
| [`macos/`](macos/) | macOS 原生实现（Swift 5 / AppKit / SwiftUI / AVFoundation，macOS 15+） |
| [`windows/`](windows/) | Windows 原生实现（Python 3.12 / PySide6 / Qt6 / `QVideoWidget` / PyAV / WinRT OCR） |
| [`scripts/sync_readme.py`](scripts/sync_readme.py) | 零依赖自动同步脚本：读取版本、日志与格式定义，更新 `README.md` 与双主题 SVG |
| [`.github/workflows/release.yml`](.github/workflows/release.yml) | 双端发布构建与 GitHub Release 工作流 |
| [`.github/workflows/sync-readme.yml`](.github/workflows/sync-readme.yml) | 每次更新/发布自动运行 `sync_readme.py` 并回写 `main` 的工作流 |

---

<details>
<summary><strong>支持格式全清单（自动同步）</strong></summary>

<br />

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
<summary><strong>常用快捷键速查</strong></summary>

<br />

| 快捷键 | 功能 |
| :--- | :--- |
| `←` / `→` 或 `A` / `D` | 上一张 / 下一张 |
| `滚轮` / 按住中键拖动 | 平滑缩放（或翻页）/ 任意模式平移大图 |
| `双击图片` | 默认切换全屏；可在设置切换为定点智能放大 / `1:1` |
| `Space` / `[` `]` / `Shift+←/→` | 播放或暂停视频/动图 / 按帧步进 / 按秒快退快进 |
| `1` / `0` / `F` / `Tab` | `1:1` 实际大小 / 适应窗口 / 全屏 / 临时固定工具栏 |
| `C` / `Enter` / `Esc` | 裁剪与去透明边 / 应用裁剪 / 取消或退出全屏 |
| `L` / `R` / `H` / `V` / `Ctrl+Z` | 左旋 / 右旋 / 水平镜像 / 垂直镜像 / 撤销编辑 |
| `Ctrl+S` / `Ctrl+Shift+S` | 导出副本或格式转换 / 批量格式转换与缩放 |
| `P` / `O` / `I` / `T` / `G` | 桌面贴图 / 离线 OCR / EXIF 直方图 / 胶片条 / 网格画廊 |
| `Delete` / `,` | 移至回收站 / 打开偏好设置 |

</details>

<details>
<summary><strong>本地源码构建、自检与自动发版</strong></summary>

<br />

#### macOS (`macos/`)

在安装 Xcode 与 macOS 15 SDK 的 Mac 上执行（详见 [macOS 使用说明](macos/使用说明.txt)）：

```sh
cd macos
zsh build.sh
python3 Tools/run_selftest.py
python3 Tools/test_upgrade.py
python3 Tools/make_release.py dist
python3 Tools/verify_release.py dist
```

#### Windows (`windows/`)

在装有 Python 3.12+ 的 Windows 环境执行（详见 [Windows README](windows/README.md)）：

```powershell
cd windows
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt

# 源码运行
.\.venv\Scripts\python.exe main.py

# 打包为免安装绿色版（dist\WhiteSee\WhiteSee.exe）
.\.venv\Scripts\python.exe -m pip install pyinstaller
.\.venv\Scripts\python.exe -m PyInstaller --noconfirm WhiteSee.spec --distpath dist
```

#### README 自动同步与打标发版

每次更新 `CHANGELOG.md`、版本号或支持格式后，可本地执行（或交由 GitHub Actions [`sync-readme.yml`](.github/workflows/sync-readme.yml) 自动提交同步）：

```sh
python scripts/sync_readme.py
python scripts/sync_readme.py --check
```

推送版本标签即可自动触发 Windows `Setup.exe` / `Portable.zip` 构建并发布到 GitHub Release（macOS 包通过 `workflow_dispatch` 或 Mac mini 补传）：

<!-- AUTO:RELEASE_CMD:START -->
```sh
git tag v1.11.27
git push origin v1.11.27
```
<!-- AUTO:RELEASE_CMD:END -->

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

<sub>WhiteSee · 持续迭代中 · 问题反馈与建议欢迎提交 <a href="https://github.com/Baicaioo1/WhiteSee/issues">Issues</a></sub>

</div>
