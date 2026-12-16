# WhiteSee

WhiteSee 是一款原生 macOS 看图工具，使用 Swift、AppKit 和 SwiftUI 开发。当前版本为 **1.10.1**，支持 macOS 15 及以上系统，包含 Apple 芯片与 Intel 两种架构。

## 看图与编辑

- 打开单张图片或文件夹，用方向键切图，滚轮以指针为中心缩放。按住鼠标中键即可拖动大图。
- 为透明 PNG 设置纯色画布和独立的透明棋盘，支持三种配色和三种格子大小。导出的 PNG 保留透明度。
- 在原图上选字并右键复制，支持跨行选择、识别全文和提取主体。
- 支持裁剪、旋转、翻转、桌面贴图、幻灯片及批量导出。
- 拖动分隔线调整栏高，双击恢复默认高度。可开启自动隐藏工具栏，也可按格式设置默认看图应用。

完整操作与快捷键见 [使用说明](使用说明.txt)。

## 构建

在装有 Xcode 和 macOS SDK 的 Mac 上，进入项目根目录执行以下命令。

```sh
zsh build.sh
```

构建结果位于 `build/WhiteSee.app`。脚本调用 Swift 编译器生成通用二进制，并使用本地临时签名。当前版本用于内部测试，未经过 Apple 公证。

## 测试和打包

在构建完成后使用 Python 3 运行隔离自检。脚本为测试应用使用独立标识，生成测试图片，并清理临时应用的系统登记。

```sh
python3 Tools/run_selftest.py
python3 Tools/test_upgrade.py
```

自检通过后可生成并校验内部测试安装包。请使用尚未存放同版安装包的输出目录。

```sh
python3 Tools/make_release.py dist
python3 Tools/verify_release.py dist
```

以上命令仅生成并校验安装包。若需要更新本机应用，请先退出 WhiteSee，再使用生成的 PKG。项目维护流程见 [AGENTS.md](AGENTS.md)。

## 目录

| 路径 | 用途 |
| --- | --- |
| `Sources/` | 看图窗口、图像处理、文字识别、设置与自检 |
| `Assets/` | 当前图标的源图和设计说明 |
| `Tools/` | 图标生成、自检、应用副本清理及打包校验 |
| `Tools/Installer/` | 安装脚本与旧版本迁移 |
| `Info.plist` | 版本、文件类型和 macOS 权限说明 |
