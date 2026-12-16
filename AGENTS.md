# WhiteSee 项目维护约定

本仓库包含 `macos/` 与 `windows/` 两个平台实现，维护双端时须遵守以下约定。

## macOS（`macos/`）

用户要求每次自检清理冗余，避免 macOS“打开方式”出现多个版本。

- 使用 `python3 macos/Tools/run_selftest.py`（或在 `macos/` 目录内执行 `python3 Tools/run_selftest.py`）执行自检。它采用独立标识、不声明文档类型的临时 App，并在退出、失败或超时后注销及移除；禁止直接对生产标识的 App 运行 `--self-test`。
- 自检后的 `macos/Tools/app_hygiene.py` 定向清理本项目的旧测试副本与 LaunchServices 登记，并移除已停止自检的独立偏好和缓存。不能重建全局 LaunchServices 数据库，不能删除无关软件或正式版偏好。
- 发布时进入 `macos/` 使用 `python3 Tools/make_release.py dist` 及 `python3 Tools/verify_release.py dist --install-local`。核对安装包、自检和已安装版本的文件一致后清除构建 App；备份改为经过逐文件校验的 ZIP。
- 正在运行的 App 不强制退出。清理前检查是否正在使用，保留仍在使用的文件；更新后告知用户重新打开新版。
- 保留 `local.baicai.yinglan` 应用标识和现有设置键以兼容用户偏好。显示名称为 WhiteSee。
- 测试只使用项目生成的图片、独立粘贴板和测试窗口，不读取或操作用户当前图片，不修改用户剪贴板。

## Windows（`windows/`）

- 使用 Python 3.12+ 与 PySide6 维护源码；打包时务必通过 `python.exe -m PyInstaller --noconfirm WhiteSee.spec --distpath dist` 调用模块（避免移动目录后 `.venv\Scripts\pyinstaller.exe` wrapper 路径失效）。
- 无界面自检使用 `QT_QPA_PLATFORM=offscreen`，覆盖 `python -m py_compile` 与核心界面/裁剪/导出流程冒烟测试，禁止改动或读取用户真实图片与正式配置。
- Windows 文件关联注册严格仅操作当前用户 `HKCU\Software\Classes`（`WhiteSee.ImageViewer.1`），保持无需管理员权限；禁止向仓库提交 `.venv/`、`build/`、`dist/` 或 `.config/`。

## 双端一致性检查

- 发版前同步检查 `macos/Info.plist`（`CFBundleShortVersionString`）与 `windows/picview/__init__.py`（`__version__`）、`windows/version_info.txt` 版本号一致。
- 应用图标以 `macos/Assets/WhiteSee-AppIcon.png` 为唯一视觉源图，同步对应 `macos/AppIcon.icns` 与 `windows/assets/app_icon_256.png`、`windows/assets/whitesee.ico`。
