# WhiteSee 项目维护约定

用户要求每次自检清理冗余，避免 macOS“打开方式”出现多个版本。

- 使用 `python3 Tools/run_selftest.py` 执行自检。它采用独立标识、不声明文档类型的临时 App，并在退出、失败或超时后注销及移除；禁止直接对生产标识的 App 运行 `--self-test`。
- 自检后的 `Tools/app_hygiene.py` 定向清理本项目的旧测试副本与 LaunchServices 登记，并移除已停止自检的独立偏好和缓存。不能重建全局 LaunchServices 数据库，不能删除无关软件或正式版偏好。
- 发布时使用 `Tools/make_release.py` 及 `Tools/verify_release.py <发布目录> --install-local`。核对安装包、自检和已安装版本的文件一致后清除构建 App；备份改为经过逐文件校验的 ZIP。
- 正在运行的 App 不强制退出。清理前检查是否正在使用，保留仍在使用的文件；更新后告知用户重新打开新版。
- 保留 `local.baicai.yinglan` 应用标识和现有设置键以兼容用户偏好。显示名称为 WhiteSee。
- 测试只使用项目生成的图片、独立粘贴板和测试窗口，不读取或操作用户当前图片，不修改用户剪贴板。
