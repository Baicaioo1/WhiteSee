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
- 更新脚本日志须写入 `$(dirname "$CACHE_DIR")/last-update-{user,admin}.log`（清理同名软链，禁止写 `/tmp` 固定名日志），重启应用禁止使用 `open -n` 以防双实例。

## Windows（`windows/`）

- 使用 Python 3.12+ 与 PySide6 维护源码；打包时务必通过 `python.exe -m PyInstaller --noconfirm WhiteSee.spec --distpath dist` 调用模块（避免移动目录后 `.venv\Scripts\pyinstaller.exe` wrapper 路径失效）。
- 无界面自检使用 `QT_QPA_PLATFORM=offscreen`，覆盖 `python -m py_compile` 与核心界面/裁剪/导出流程冒烟测试，禁止改动或读取用户真实图片与正式配置。
- Windows 文件关联注册严格仅操作当前用户 `HKCU\Software\Classes`（`WhiteSee.ImageViewer.1`），保持无需管理员权限；禁止向仓库提交 `.venv/`、`build/`、`dist/` 或 `.config/`。

## 双端一致性检查

- 发版前同步检查 `macos/Info.plist`（`CFBundleShortVersionString` 与递增 `CFBundleVersion`）、`windows/picview/__init__.py`（`__version__`）、`windows/version_info.txt`、`windows/packaging/WhiteSee.iss`（`MyAppVersion`，编辑后须保留 UTF-8 BOM `0xEF 0xBB 0xBF`）、`CHANGELOG.md`（新增 `## vX.Y.Z` 章节）、`README.md` 下载链接、`macos/Sources/UpdateChecker.swift`（`currentReleaseNotes`）及 `windows/picview/core/updater.py`（`CURRENT_RELEASE_NOTES`）保持一致。
- 更新版本号、`CHANGELOG.md` 或 `windows/picview/core/folder_scanner.py` 支持格式后，运行 `python scripts/sync_readme.py`（`--check` 校验）自动同步 `README.md`、`windows/README.md` 与 `docs/assets/*.svg`（亦由 `.github/workflows/sync-readme.yml` 在推送 `main` 或发布 Release 时自动执行）。
- 应用图标以 `macos/Assets/WhiteSee-AppIcon.png` 为唯一视觉源图，同步对应 `macos/AppIcon.icns` 与 `windows/assets/app_icon_256.png`、`windows/assets/whitesee.ico`。

## 双端发版与 Mac mini 协作约定

- **默认双端同步修改**：常规双端功能开发、缺陷修复、版本号与日志同步、Windows 本地验证重打包及 Git 提交打标均在本机统筹完成；每次修改代码前先执行 `git pull --ff-only origin main`，避免与 Mac mini 端的直接提交冲突。
- **需要调用 Mac mini 的两类场景**：
  1. **macOS 专属体验/实机视觉调试**：涉及毛玻璃/动效手感精调、macOS 原生权限或 Xcode 快速多轮试错调试时，主动建议转到 Mac mini 实机修改，并在改完后 `git push origin main`。
  2. **GitHub macOS 云端构建受阻**：当 GitHub Actions 的 `Build macOS` 因托管机队列超时（`The job was not acquired by Runner of type hosted`，`steps: 0` 被取消）或云端编译失败无法产出包时，停止重复盲目重试，立即输出对应版本 `vX.Y.Z` 的完整 Mac mini 终端子 shell 命令（自动拉取 `main`、`zsh build.sh`、`make_release.py dist` 并通过 `gh release upload --clobber` 上传 `.dmg` / `.pkg`）。
- **发版四资产闭环验收**：每次发版（含 Mac mini 补传完成后）须核验对应 GitHub Release 同时包含且仅包含 `WhiteSee-X.Y.Z-macOS-Universal.dmg`、`WhiteSee-X.Y.Z-macOS-Universal.pkg`、`WhiteSee-X.Y.Z-Windows-x64-Setup.exe` 与 `WhiteSee-X.Y.Z-Windows-x64-Portable.zip` 4 个已上传文件。
