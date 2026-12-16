# WhiteSee (v1.10.1)

WhiteSee 是一款兼顾极简毛玻璃美学与高效交互的跨平台原生桌面看图软件，目前已整合 **macOS**（Swift + AppKit + SwiftUI）与 **Windows**（Python + PySide6 / Qt6）双端代码，并统一版本号与「蓝山摄影卡片」应用图标。

## Download based on your OS

<table>
  <thead>
    <tr>
      <th align="left">OS</th>
      <th align="left">Download（点击直接下载 v1.10.1）</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td>Windows</td>
      <td>
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.10.1/WhiteSee-1.10.1-Windows-x64-Setup.exe"><img src="https://img.shields.io/badge/Setup-x64-2B7DA3?style=flat&logo=data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0id2hpdGUiPjxwYXRoIGQ9Ik0wIDMuNDQ5TDkuNzUgMi4xdjkuNDUxSDBtMTAuOTQ5LTkuNjAyTDI0IDB2MTEuNEgxMC45NDlNMCAxMi42aDkuNzV2OS40NTFMMCAyMC42OTlNMTAuOTQ5IDEyLjZIMjRWMjRsLTEyLjktMS44MDEiLz48L3N2Zz4=" height="24" alt="Windows Setup x64"></a><br>
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.10.1/WhiteSee-1.10.1-Windows-x64-Portable.zip"><img src="https://img.shields.io/badge/Portable-x64-559EC4?style=flat&logo=data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0id2hpdGUiPjxwYXRoIGQ9Ik0wIDMuNDQ5TDkuNzUgMi4xdjkuNDUxSDBtMTAuOTQ5LTkuNjAyTDI0IDB2MTEuNEgxMC45NDlNMCAxMi42aDkuNzV2OS40NTFMMCAyMC42OTlNMTAuOTQ5IDEyLjZIMjRWMjRsLTEyLjktMS44MDEiLz48L3N2Zz4=" height="24" alt="Windows Portable x64"></a>
      </td>
    </tr>
    <tr>
      <td>macOS</td>
      <td>
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.10.1/WhiteSee-1.10.1-macOS-Universal.dmg"><img src="https://img.shields.io/badge/DMG-Apple%20Silicon%20%26%20Intel-000000?style=flat&logo=apple&logoColor=white" height="24" alt="macOS DMG"></a><br>
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.10.1/WhiteSee-1.10.1-macOS-Universal.pkg"><img src="https://img.shields.io/badge/PKG-Apple%20Silicon%20%26%20Intel-0A84FF?style=flat&logo=apple&logoColor=white" height="24" alt="macOS PKG"></a>
      </td>
    </tr>
  </tbody>
</table>

> 更多历史版本与完整说明见 [Releases](https://github.com/Baicaioo1/WhiteSee/releases)。Windows 提供 **Setup x64（`.exe` 直装版）** 与 **Portable x64（免安装便携版）**；macOS 提供 **Apple 芯片 & Intel 通用 `.dmg` / `.pkg`**。

## 仓库结构

| 路径 | 说明 |
| :--- | :--- |
| [`macos/`](macos/) | macOS 原生版本（Swift 5 / AppKit / SwiftUI，支持 Apple Silicon 与 Intel，macOS 15+） |
| [`windows/`](windows/) | Windows 极简版（PySide6 / Qt6 + WinRT 离线 OCR + HKCU 格式关联与默认应用管理） |
| [`.github/workflows/release.yml`](.github/workflows/release.yml) | 双端 GitHub Actions 自动构建与联合发布工作流 |

## 核心特性（双端同步 v1.10.1）

- **极简无边框沉浸看图**：支持多策略窗口自适应、鼠标中心平滑缩放、大图滚轮中键平移，以及工具栏自动隐藏（`Tab` 键可临时固定，也可设为始终显示）。
- **画布背景与透明棋盘格**：支持深色、浅色与自定义纯色画布背景；支持柔和浅灰、柔和深灰与经典对比透明棋盘格及小/中/大三种格子密度。
- **非破坏性裁剪与去透明边 (`C`)**：交互式 8 手柄裁剪框，支持常用/自定义比例、横竖切换、像素尺寸输入、方向键微调、九宫格辅助线，以及一键「去透明边」（保留半透明阴影，支持留边），多步 `Ctrl+Z` / `⌘Z` 撤销。
- **贴图、桌面便签与全局热键**：一键将当前图或剪贴板图片钉在桌面（滚轮缩放、`Ctrl+滚轮` 调透明度）；支持全局热键（macOS `⌥⌘N` / Windows `Ctrl+Alt+N`）将剪贴板钉为贴图或可编辑桌面便签。
- **多视图、离线文字识别与系统文件关联**：支持网格画廊与缩略图胶片条（含丰富右键上下文菜单）、EXIF 与 RGB/亮度直方图、本机离线 OCR 识字、单张导出副本与批量格式转换/缩放（保留 PNG 透明度），以及系统图片格式默认关联管理。

## 本地构建与验证

### macOS (`macos/`)

在安装 Xcode 与 macOS 15 SDK 的 Mac 上执行：

```sh
cd macos
zsh build.sh
python3 Tools/run_selftest.py
python3 Tools/test_upgrade.py
python3 Tools/make_release.py dist
python3 Tools/verify_release.py dist
```

详细操作说明见 [macOS 使用说明](macos/使用说明.txt)。

### Windows (`windows/`)

在装有 Python 3.12+ 的 Windows 环境执行：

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

详细快捷键与说明见 [Windows README](windows/README.md)。

## 自动发版工作流

推送 `v*` 版本标签即可同时触发 GitHub Actions 中的 macOS 通用安装包（`.dmg` / `.pkg`）与 Windows 直装版/便携版（`Setup.exe` / `Portable.zip`）构建，并自动发布到同一个 GitHub Release：

```sh
git tag v1.10.1
git push origin v1.10.1
```
