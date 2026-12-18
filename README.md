# WhiteSee (v1.11.12)

WhiteSee 是一款兼顾极简毛玻璃美学与高效交互的跨平台原生桌面看图与实况/视频浏览软件，已整合 **macOS**（Swift + AppKit + SwiftUI）与 **Windows**（Python + PySide6 / Qt6）双端代码，支持应用内检查更新与「蓝山摄影卡片」统一应用图标。

## Download based on your OS

<table>
  <thead>
    <tr>
      <th align="left">OS</th>
      <th align="left">Download（点击直接下载 v1.11.12）</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td>Windows</td>
      <td>
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.12/WhiteSee-1.11.12-Windows-x64-Setup.exe"><img src="https://img.shields.io/badge/Setup-x64-2B7DA3?style=flat&logo=data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0id2hpdGUiPjxwYXRoIGQ9Ik0wIDMuNDQ5TDkuNzUgMi4xdjkuNDUxSDBtMTAuOTQ5LTkuNjAyTDI0IDB2MTEuNEgxMC45NDlNMCAxMi42aDkuNzV2OS40NTFMMCAyMC42OTlNMTAuOTQ5IDEyLjZIMjRWMjRsLTEyLjktMS44MDEiLz48L3N2Zz4=" height="24" alt="Windows Setup x64"></a><br>
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.12/WhiteSee-1.11.12-Windows-x64-Portable.zip"><img src="https://img.shields.io/badge/Portable-x64-559EC4?style=flat&logo=data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0id2hpdGUiPjxwYXRoIGQ9Ik0wIDMuNDQ5TDkuNzUgMi4xdjkuNDUxSDBtMTAuOTQ5LTkuNjAyTDI0IDB2MTEuNEgxMC45NDlNMCAxMi42aDkuNzV2OS40NTFMMCAyMC42OTlNMTAuOTQ5IDEyLjZIMjRWMjRsLTEyLjktMS44MDEiLz48L3N2Zz4=" height="24" alt="Windows Portable x64"></a>
      </td>
    </tr>
    <tr>
      <td>macOS</td>
      <td>
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.12/WhiteSee-1.11.12-macOS-Universal.dmg"><img src="https://img.shields.io/badge/DMG-Apple%20Silicon%20%26%20Intel-000000?style=flat&logo=apple&logoColor=white" height="24" alt="macOS DMG"></a><br>
        <a href="https://github.com/Baicaioo1/WhiteSee/releases/download/v1.11.12/WhiteSee-1.11.12-macOS-Universal.pkg"><img src="https://img.shields.io/badge/PKG-Apple%20Silicon%20%26%20Intel-0A84FF?style=flat&logo=apple&logoColor=white" height="24" alt="macOS PKG"></a>
      </td>
    </tr>
  </tbody>
</table>

> 更多历史版本与完整说明见 [Releases](https://github.com/Baicaioo1/WhiteSee/releases)。Windows 提供 **Setup x64（`.exe` 直装版）** 与 **Portable x64（免安装便携版）**；macOS 提供 **Apple 芯片 & Intel 通用 `.dmg` / `.pkg`**。

## 仓库结构

| 路径 | 说明 |
| :--- | :--- |
| [`macos/`](macos/) | macOS 原生版本（Swift 5 / AppKit / SwiftUI / AVFoundation，Apple Silicon + Intel，macOS 15+） |
| [`windows/`](windows/) | Windows 极简版（PySide6 / Qt6 + QtMultimedia + PyAV + WinRT 离线 OCR） |
| [`.github/workflows/release.yml`](.github/workflows/release.yml) | 双端 GitHub Actions 自动构建与联合发布工作流 |

## 核心特性（双端同步 v1.11.12）

- **丝滑缩放与 Mac 级毛玻璃视觉**：双端统一深黑曜石毛玻璃质感（Windows 支持原生 DWM Acrylic 透视窗体与栏内模糊），Mipmap 抗锯齿降采样与高精度矢量绘制彻底消除线条毛边；支持多窗口按不同文件夹自动独立打开。
- **实况照片（Live Photo）与视频浏览**：双端自动识别 Apple 配对实况（HEIC/JPG + MOV）及动态照片，全面支持 21 种主流视频格式（含 MKV/WebM/AVI/WMV/FLV/TS/MPG/3GP/VOB/RMVB 兼容桥接）、16 格高清进度条缩略图放大预览、音量条调节、`[ / ]` 按帧步进、`Shift+←/→` 按秒定位及一键截取当前帧。
- **图片、视频与实况全能转换**：支持单图 / 批量格式转换，支持视频与实况转 GIF 动图、MP4/MOV 视频、当前静态帧或导出实况配对组，也支持将静态图生成 MP4 短视频。
- **应用内更新检查与下载（热更新）**：启动自动检测 GitHub Releases 新版本或手动「检查更新」，支持更新日志查看及一键下载安装包 / 便携版自动替换重启。
- **非破坏性裁剪、贴图与系统关联**：8 手柄比例/透明边裁剪、桌面贴图与全局便签、离线 OCR 识字、透明棋盘格、以及图片/视频「打开方式」全格式注册（遵从 Windows UCPD 与 macOS 系统默认确认）。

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
git tag v1.11.4
git push origin v1.11.4
```
