# WhiteSee 更新日志

## v1.11.30
- **优化竖屏与窄窗视频播放空间占比**：
  - **消除多层底栏叠加**：macOS 取消视频播放时的停靠式独立控制栏，统一改为画面底部悬浮胶囊（竖屏视频同时收起底栏，释放更多垂直画面）；Windows 纯视频播放时自动隐藏底部 22 键图片工具栏。
  - **超薄紧凑播放栏（`38px`）**：当为竖屏视频（`高 > 宽`）或窗口宽度 `< 780px` 时自动切换单行紧凑布局，仅保留播放/暂停、细进度条（拖动时临时展开胶片预览条）、精简时间 `mm:ss/mm:ss`、音量图标（点击弹出迷你音量条）与 `···` 更多菜单（收纳跳秒/逐帧、倍速、截帧、转换及常用入口）。
  - **播放自动隐藏与设置项**：双端新增「播放视频时自动隐藏控制栏」开关（默认开启），播放中鼠标静止 1.8 秒或移出窗口后平滑淡出，暂停/移入/拖动进度条或打开菜单立即浮现（按 `Tab` 可临时锁定）。
  - **顶栏瘦身与放宽 macOS 最小窗口宽度**：竖屏视频或窄窗下顶栏收薄至 `36~40px` 并去重视频截帧/转换按钮，保留完整顶栏拖拽与省略文件名；macOS 最小窗口宽度由 `800pt` 放宽至 `420pt`（`420×500`），可紧贴 9:16 竖屏视频观看。
- **回归测试与双端同步**：macOS 隔离自检扩充至 **310** 项，Windows 新增 `TestPortraitVideoChrome` 回归用例。

## v1.11.29
- **跨平台转码引擎加固与详细参数面板**：新增 MKV / WebM 容器目标与完整视频转码参数（编码器、分辨率、帧率、质量/码率、速度档位、音频模式/码率、时间片段裁切、faststart 及 SDR 8-bit 兼容选项）；macOS 升级 FFmpeg（`-fflags +genpts+discardcorrupt`、动态超时、实时进度、多级降级）与无死锁原生双队列管线，Windows 重写 PyAV 合理时基单调 PTS、音频 EOF flush、坏包容错与编码器回退链；双端启用 `.whitesee-tc-*` 原子临时文件、输出时长完整性失败封闭校验（`>= 90%`）、长视频 GIF 全程导出（不静默截断）及真正可取消转码。
- **窗口拖拽改为仅限顶栏响应**：双端移除照片画布内拖动移动窗口的行为，避免与缩放平移、文字划选及对比操作冲突；macOS 迁移旧版 `dragAction == "window"` 设置至 `"pan"`，并在标准顶栏、紧凑顶栏与 A/B 对比顶栏提供原生窗口拖动与双击缩放；Windows 断开画布窗口拖动并保留顶栏原生拖动。
- **图片文字默认自动识别与原地划选复制**：macOS 降低 Vision 最小字号阈值（`minimumTextHeight = 0.0`）、启用多语言自动检测（中/英/日/韩）并新增右键「复制当前行文字」与「复制全部识别文字」；Windows 默认开启防抖后台自动 OCR（带代际守卫与即时缓存复用），支持画布内无边框原地划选、双击选整行、`Shift+点击` 扩选、`Ctrl+A`/`Ctrl+C`/`Esc` 快捷键及右键复制。
- **回归测试与双端同步**：macOS 隔离自检扩充至 **305** 项，Windows 单元测试扩充至 **13** 项全部通过。

## v1.11.28
- **修复双视频 A/B 对比互换崩溃与预读取消阻塞**：`CompareModel.swap()` 基于 `asset` 重建 `AVPlayerItem` 避免 `AVPlayerItem` 多宿主异常，并补齐 `attachVideo`/`seek` 代际校验；`ViewerModel` 在预读目标匹配时保留 `prefetchTask` 并将实况检测移至原子提交前。
- **双端更新器失败封闭与校验清单合并**：macOS 与 Windows 统一强制 SHA-256 校验（支持 `SHA256SUMS.txt` 回退）与 prerelease semver 比较；Windows 改为单句柄锁写、`Content-Range` 起始偏移校验及 `robocopy /MIR /XD .config`；双端发布流自动合并维护同一份 `SHA256SUMS.txt`。
- **媒体缓存、进程取消与测试**：流式提取 Motion Photo、FNV-1a 稳定缓存键、512 MB 临时缓存淘汰、FFmpeg 子进程即时取消、APNG 不缓存与 Windows 256 MB 字节预算缓存；关闭 PyInstaller UPX；新增 Windows 单元测试（8/8），macOS 自检扩充至 296 项，Universal 构建改为双架构并行。

## v1.11.27
- **优化 macOS 端缩略图滑动流畅度（单图底栏与 A/B 对比选片条共用）**：
  - [ThumbnailStripView.swift](macos/Sources/ThumbnailStripView.swift)：引入 `ThumbnailScrollController`（父视图 `@State` 持有、仅 `ThumbnailSliderBar` 订阅）与 `ThumbnailScrollBridge` 直驱底层 `NSScrollView`，消除每帧滚动触发整个 `LazyHStack` 重建与 `Array(items.enumerated())` 开销；`ThumbnailLoader` 接入 `withTaskCancellationHandler` + `CancelBox` 即时取消离屏排队解码；滚轮回调同步直驱滚动并移除滑块冗余隐式动画。
  - [ViewerViews.swift](macos/Sources/ViewerViews.swift) 与 [ImageEngine.swift](macos/Sources/ImageEngine.swift)：`ThumbnailCell` 同步命中内存缓存避免占位闪烁并仅在选中/悬停时绘制阴影；静态初始化缩略图缓存上限至 `600` 张 / `96 MB`，小视频缩略图关键帧时间容差放宽为 `.positiveInfinity`。
- **新增 macOS `.pkg` 下载更新后删除提示**：
  - [UpdateChecker.swift](macos/Sources/UpdateChecker.swift)：在「安装包已就绪」（`.readyToInstall`）界面新增一键 **「删除安装包」** 按钮（删除后展示 `.packageDeleted` 提示），并在升级重启与版本检查时保留应用更新缓存目录内已过期/当前版本的 `.pkg`（自动清理 `.part` 等临时文件），于 `.whatsNew` 与 `.upToDate` 弹出 **删除提示卡片**（支持「删除安装包」「在访达中显示」「暂保留」）。
- **回归验证与双端同步**：[SelfTest.swift](macos/Sources/SelfTest.swift) 补充 `ThumbnailLoader` 取消即时返回与残留 `.pkg` 检测/删除回归检查（总计 **288** 项通过，无新增警告）；同步 Windows 端至 `v1.11.27`。

## v1.11.26
- **修复 macOS 端缩略图出现两条滑块的问题**：
  - [ThumbnailStripView.swift](macos/Sources/ThumbnailStripView.swift) 将共享缩略图列表（单图底栏与 A/B 对比选片条）由 `ScrollView(.horizontal)` + `.scrollIndicators(.hidden)` 改为 `ScrollView(.horizontal, showsIndicators: false)` + `.scrollIndicators(.never)`，彻底禁止外接鼠标或 legacy 滚动条策略（`preferredScrollerStyle == 0`）下生成系统原生 `NSScroller`（`17pt`）。
  - [SelfTest.swift](macos/Sources/SelfTest.swift) 补充视图层级回归检查，校验 `NSScrollView` 确实存在且不包含任何原生 `NSScroller`（总计 **285** 项通过，未引入新警告）。
- **双端版本同步**：同步 Windows 端至 `v1.11.26` 保持双端版本号与热更新元数据一致。

## v1.11.25
- **重构 macOS 应用内更新为 `.pkg` 原生安装器引导流程**：
  - 移除易受系统权限与后台生命周期影响的应用内静默替换、管理员提权脚本与自动重启逻辑；保留高速 4 路加速下载与 SHA-256 缓存复用，新增 `.pkg` 完整性校验（`xar!` 文件头与最小体积校验）及隔离属性清理。
  - 下载完成后自动拉起系统原生「安装器」（`Installer.app`），并在更新弹窗提供 **「打开安装器 (.pkg)」**、**「在访达中显示」** 与 **「退出 WhiteSee」** 按钮，确保升级可控且结果明确。
- **优化双端单图与 A/B 对比窗口尺寸隔离及自适应约束**：
  - **macOS**：移除旧版 `setFrameAutosaveName` 自动保存绑定（摆脱被历史放大窗口污染的 `NSWindow Frame YinglanViewer`），改用独立 `savedNormalWindowFrame` 键（默认 `1080×720`）；退出对比或关闭窗口时仅保存对比前正常窗口尺寸。
  - **Windows**：默认窗口尺寸统一为 `1080×720`（初始化按可用屏幕 `90%` 钳制）；对比期间拦截单图自适应并锚定 `_pre_compare_geometry`，关闭窗口时仅保存对比前尺寸。
  - **双端对比几何算法收敛**：限制宽高比在 `0.45...2.4`，按屏幕可见区与基础窗口比例受控缩放（`sideBySide` 上限 `min(visibleW * 0.86, max(baseW * 1.65, 1360))`，`overlaySlider` 上限 `min(visibleW * 0.80, max(baseW * 1.15, 1120))`，高度上限 `visibleH * 0.82`），并增加异步适应会话 ID 守卫防止过期回调覆盖。
  - **回归校验**：macOS `SelfTest` 284 项通过（覆盖 `.pkg` 校验、小屏钳制、对比不漂移与退出恢复原窗口尺寸），Windows 全部 31 个 Python 文件通过语法与尺寸约束静态校验。

## v1.11.24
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

## v1.11.23
- **彻底修复 macOS 应用内更新输入密码退出后仍为旧版的问题**：
  - 重构 [UpdateChecker.swift](macos/Sources/UpdateChecker.swift) 为两阶段更新：**阶段 1** 在退出前同步执行原子替换（`osascript` 同步调用 `/bin/sh`，移除会被 macOS `authtrampoline` 立即终止的后台 `nohup ... &`），替换后自动 `chown -R` 移交当前用户所有权（后续升级无需再输密码）；**阶段 2** 直接从磁盘读取 `Contents/Info.plist` 确认新版本已落盘后，再通过 `Darwin.posix_spawn(POSIX_SPAWN_SETSID)` 启动独立用户会话重启脚本并退出；若授权取消或替换未生效则保留缓存包并打开系统安装器，绝不误退回旧版。
  - 修复 `v1.11.22` 中 `buildDirectSwapScript` / `buildAdminInstallScript` 在 `CACHE_DIR` 定义前就展开 `LOG_DIR="$(dirname "$CACHE_DIR")"` 导致在 `cwd=/` 只读根目录写日志报错中止的顺序缺陷，并为管理员日志补充 `EXIT trap` 所有权移交。
  - 在 [SelfTest.swift](macos/Sources/SelfTest.swift) 补充回归测试：校验提权命令不含 `nohup`/`&`、`CACHE_DIR=` 先于 `LOG_DIR=`、`/bin/sh -n` 语法校验，并在 `cwd=/` 下真实执行 `buildDirectSwapScript` 验证磁盘版本更新与缓存清理（总计 277 项通过）。
- **双端版本同步**：同步 Windows 端至 `v1.11.23` 保持双端版本号与热更新元数据一致。

## v1.11.22
- **修复 Windows 端视频与实况照片无法正常播放（静态抽动）及后续工具栏点击失效**：
  - 移除在 `WA_TranslucentBackground` 无边框 DWM 窗体中导致视频合成异常、几何避让抖动循环及全窗工具栏点击失效的原生子窗口 `QVideoWidget`（`WA_NativeWindow`），恢复纯 alien `QVideoSink` → `ImageCanvas` 渲染管线并移除全局事件过滤器与无用 `QtMultimediaWidgets` 打包依赖。
  - 新增 `_video_frame_to_qimage()` 处理帧旋转（`0°/90°/180°/270°`）与水平镜像元数据及 `QVideoFrame` 只读 `map/unmap` 兜底；连续空帧时自动升级为 `prepare_compatible_playback_mp4(..., force_transcode=True)` 强制转码 8-bit `yuv420p` H.264/AAC；修复懒创建 `video_bar` 未继承实时工具栏显示与可点击状态，以及实况切回静态图时的缩放跳变。
- **修复 Windows 端视频页面无法自适应缩放**：
  - 视频模式在默认「智能适应」策略下随视口与全屏自适应缩放（不再卡死 `1.0` 上限，全屏自动去边距），修复「铺满画布」策略调整窗口大小时不跟随的问题；补齐进入视频模式、窗口缩放、切换全屏及视频帧尺寸变化（海报帧 → 4K / 实况静图 → `.mov`）的自动重适配与整帧重绘。
- **macOS 安全与构建兼容加固**：
  - 移除 macOS 更新脚本 `/tmp` 固定日志与 `open -n`（改为缓存目录独立日志），收紧 CI 权限，修复 Xcode 27.3 / Swift 6.4 在 `SelfTest`、`SettingsView` 与 `UpdateChecker` 中的编译兼容性，并新增本机 macOS Universal 打包上传脚本 `macos/upload_release.sh`。

## v1.11.21
- **彻底解决 macOS 设置页面阻断更新重启的问题**：
  - 将 macOS「设置」从窗口模态 SwiftUI `.sheet(isPresented: $model.showSettings)` 重构为原生独立非模态 `NSWindow`（由 `AppCoordinator.showSettings(for:)` 与 `closeSettingsWindow()` 统一管理并实时同步深浅主题），彻底消除退出时主窗口被附加 sheet 拦截及关闭动画超时的问题。
  - 在 `AppCoordinator` 实现 `applicationShouldTerminate(_:)`（关闭设置窗口、隐藏引导窗、清理残留模态并返回 `.terminateNow`），同步强化 `UpdateChecker.terminateForUpdate()` 在重启前关闭设置窗口并隐藏其它非更新窗口。
  - 调整 `ViewerModel.focusCanvas()`，主窗口聚焦时即便独立设置窗口同时打开也能正常使用方向键切图；清理 `SettingsView` 遗留版本回退值。
  - 在 `SelfTest` 新增回归测试验证设置窗口为非模态独立窗口（`sheetParent == nil`）、更新清理与 `applicationShouldTerminate` 均正常关闭设置窗口。
- **双端版本同步**：同步 Windows 端至 `v1.11.21` 保持双端版本号与热更新元数据一致。

## v1.11.20
- **修复双端缩略图栏快速点击时自动位移错选**：
  - **Windows**：为 `FilmstripBar` 禁用 `autoScroll` 并启用像素级滚动；新增 `row_clicked` 接管鼠标左键按压与双击事件并锁定水平滚动条位置，直接点击缩略图时保持视图原地不动（不再因 `PositionAtCenter` 导致下一击误点其它图片）；键盘方向键等外部切图仍自动居中跟随。
  - **macOS**：`ViewerRoot` 记录 `lastThumbnailClickIndex`，直接点击缩略图时跳过 `proxy.scrollTo(..., anchor: .center)` 自动居中位移；方向键等外部切换保留平滑居中动画。
- **双端缩略图悬停/选中边框重构为纯线条 + 柔和外发光**：
  - **Windows**：移除导致图标遮挡直边只露四角图案的 QSS `QListWidget::item` 边框样式，新增 `_FilmstripItemDelegate` 在缩略图内采用子像素抗锯齿 `QBrush` 圆角填充，并将纯线条圆角边框及多层柔和外发光（悬停白光、选中蓝光、选中悬停青光）绘制在缩略图顶层。
  - **macOS**：`ThumbnailCell` 同步升级为 `style: .continuous` 连续圆角纯线条边框与柔和外发光 `.shadow(...)`，并加入 `0.12s` 悬停/选中过渡动画。
- **大幅提升 Windows 图片信息等浮层毛玻璃模糊背景分辨率并修复采样错位**：`get_blurred_backdrop()` 由原先二次缩小至 `~9%`（`118×74` 色块级模糊）升级为整窗最高 `768px` 分辨率真实 `PIL.ImageFilter.GaussianBlur` 高斯模糊（环境铺满 + 画布 1:1 叠合，按画布版本缓存）；同时修复 `paint_frosted_panel()` 中 `canvas.mapFrom` 返回负窗口坐标导致信息栏背景平铺错位的问题，并为长文件路径补充零宽换行断点避免硬裁切。

## v1.11.19
- **修复 macOS 自动更新卡在「授权已通过，正在自动替换并重启 WhiteSee…」**：
  - 根因：从「设置」弹窗（SwiftUI `.sheet`）内发起更新时，附着在主窗口上的未关闭 sheet 会使 AppKit 静默拦截 `NSApp.terminate(nil)` 导致旧进程不退出；同时原后台脚本缺少退出信号升级与用户降权重启。
  - 退出前自动关闭设置/导出/批量/帮助/回收站确认等附加 sheet 与模态会话，并加入 `0.12s` 卸载等待与 `0.35s` `exit(0)` 兜底；后台替换脚本新增 `SIGTERM` → `SIGKILL` 退出升级。
  - 提权替换脚本改为按当前登录用户降权拉起（`/bin/launchctl asuser` + `/usr/bin/sudo -H -u`），补齐 `installer` 回退路径的所有权移交，并写入独立诊断日志 `/tmp/whitesee-update-admin.log` 与 `/tmp/whitesee-update-user.log`。
  - 新增 `SelfTest` 回归测试覆盖附加 sheet 清理及双脚本关键指令校验。
- **加固 Windows 嵌套弹窗更新退出流程**：从设置弹窗内触发 `UpdateDialog` 完成下载并准备重启时，自动关闭全部可见顶层窗口并调用 `self.accept()` 再执行 `app.quit()`，防止嵌套模态事件循环阻断退出。

## v1.11.18
- **彻底消除双端按钮与毛玻璃圆角边缘毛刺**：
  - **Windows**：修复 `paint_frosted_panel` 中 `setClipPath` 引起的 1-bit 圆角边缘锯齿，改用 `QBrush + QTransform` 在 `fillPath` 内实现子像素抗锯齿模糊采样，并将圆角/圆形路径内缩 `1.0px` 防止高分屏裁切抗锯齿光晕；修复 `VectorSvgIconEngine` 按屏幕 DPR 缓存位图导致内图标锯齿与模糊的问题，改为直绘矢量 SVG 路径并补齐 `EdgeNavButton` 抗锯齿；新增原生矢量自绘 `SmoothButton` 并重构 `IconButton`（含设置页 `选色…` 按钮对齐），彻底告别 QSS `border-radius` 锯齿（覆盖顶栏、底栏工具条、左右切图钮、欢迎页、视频控制栏、裁剪栏、设置页与更新弹窗）。
  - **macOS**：移除托管 `NSVisualEffectView` 上的 SwiftUI `.clipShape(...)` 锯齿裁切，改为原生 `PassThroughVisualEffectView.maskImage` 高分抗锯齿遮罩与 `.continuous` 连续圆角曲线；消除 `EdgeNavArrowButton` 双层重叠描边，并将 `ToolButton`、缩略图选中边框（改为 `.strokeBorder`）、视频控制栏、设置侧栏与悬停提示统一升级为 `0.75pt` 连续圆角精细描边。

## v1.11.17
- **双端更新包持久化缓存与旧包自动清理**：下载后的安装包持久化保存在应用缓存目录（Windows `%LOCALAPPDATA%\WhiteSee\UpdateCache`、macOS `~/Library/Caches/local.baicai.yinglan/Updates`）并写入版本/大小/`SHA-256` 校验元数据；若因系统设置、授权取消或其它原因中断安装，下次打开仍为同一版本时直接复用本地缓存安装，无需重复下载；检测到更高版本或升级完成后自动清除旧版残留包与临时分片。
- **双端 GitHub 下载速度优化（零信任校验）**：自动解析 GitHub Releases API 官方资产 `size` 与 `sha256` 摘要，并发竞速优选最快通道（`GitHub 直连` 与 `hk.gh-proxy.org` / `gh-proxy.org` / `ghproxy.net`）并启用 4 线程 HTTP Range 分片并发下载（macOS 同步移除原逐字节读取循环），校验不通过自动剔除并回退 GitHub 直连，实时展示当前通道与下载速率。
- **修复 macOS 更新卡死与误弹访达问题**：分离提权脚本标准输入/输出流并加入 `nohup` 脱离保护，消除 `osascript` 等待 `oldPID` 退出导致的 24 秒死锁；授权后优先原子替换并移交当前用户所有权（后续升级免密直替），异常时显式调用系统 `Installer.app` 兜底且保留缓存包。
- **双端更新完成主动弹出新版本窗口**：安装完成重启时传入更新标记（辅以待展示版本持久化标志），新版启动后主动激活到前台并弹出「WhiteSee 已更新至 vX.Y.Z」及本次更新内容。

## v1.11.16
- **修复 macOS 信息侧栏（图片信息 / 识别全文）悬停异常居中与点击回弹位移**：修复自动隐藏模式下顶/底栏收起导致 `floatingControls` 外层 `ZStack` 宽度坍缩并被默认 `.center` 对齐拉至窗口正中的布局缺陷；固定侧栏顶部停靠间距并补齐右侧悬停判定，使触碰、点击或顶栏淡入淡出时信息面板均稳定锚定于窗口右侧不跳动，并新增 `ViewerInteractionTest` 自动化回归验证。
- **双端排查与版本同步**：核查 Windows 端 `InfoPanel` 显式几何锚定布局确认无同类位移缺陷，并同步发布 Windows `v1.11.16` 保持双端版本号与热更新元数据一致。

## v1.11.15
- **重构 Windows 视频播放为 QVideoWidget + D3D11 QRhi 零拷贝硬件渲染管线**：彻底消除先前因软件画布 `QVideoSink` 导致的每帧 GPU→CPU 纹理回读（`NoHandle` 33MB/帧）与 `frame.toImage()` CPU 色彩转换开销，实测 4K 59.94fps H.264 视频激活 `RhiTextureHandle` 零拷贝直出并实现满帧流畅播放；旋转/翻转/缩放/裁剪时无缝回退至画布路径，截帧/复制/直方图按需读取当前帧。
- **升级顶层悬浮提示与视频控制栏动态避让布局**：将 `ToastHUD` 与 `VideoPreviewPopup` 升级为免激活透明置顶浮窗确保清晰显示在原生视频层之上；控制栏显示时动态调整视频区域与边栏非重叠避让，自动隐藏后恢复全画布沉浸播放，并透传鼠标移动、双击全屏、右键菜单及滚轮切换事件。

## v1.11.14
- **消除 Windows 视频播放掉帧**：为 `VideoScrubberWidget` 16 格胶片条与 `VectorSvgIconEngine` 矢量图标补充高分位图缓存避免 60fps 下重复软件缩放与 SVG 光栅化；移除人为定时器延迟并启用 `PreciseTimer`；采用仅视频区域脏矩形局部更新与不透明底色填充；在视频播放期间自动暂停全窗 DWM Acrylic 模糊以保障满帧顺滑（停止或切回图片即自动恢复毛玻璃）。

## v1.11.13
- **重构 Windows 视频播放渲染管线（修复卡顿与未响应）**：画布改为直接绘制 `QImage` 免除每帧 `QPixmap` 上传拷贝；改用单槽最新帧合并定时呈现、打开视频改为异步首帧解码并跳过相邻视频后台预加载；播放期间跳过主线程毛玻璃重算、限定 `QLabel` 固定最小宽度防止频繁触发布局、胶片条改为仅解关键帧并延后 `280ms` 启动，彻底解决高清/4K 视频播放卡顿及未响应。
- **优化 Windows 偏好设置界面细节**：增强深色模式下 `QComboBox` 下拉框文字与指示箭头对比度，并为选中复选框补充醒目的白色内框标识。
- **修复 macOS 云端构建报错**：清理 [MediaPlayer.swift](macos/Sources/MediaPlayer.swift) 异步兼容加载闭包内的重复 `let self` 解包，恢复 macOS Universal 构建。

## v1.11.12
- **双端高清视频进度条预览**：将视频胶片轨道扩展至 16 格，提高条带与实时预览帧采样分辨率（Windows 启用 PyAV `BICUBIC` 缩放，macOS 启用 `.interpolation(.high)`），放大悬停缩略图浮窗尺寸并增加分格描边。
- **双端多格式视频全兼容**：扩展支持 21 种主流视频格式（`MP4`、`MOV`、`M4V`、`MKV`、`WebM`、`AVI`、`WMV`、`FLV`、`F4V`、`TS`、`MTS`、`M2TS`、`MPG`、`MPEG`、`3GP`、`3G2`、`OGV`、`VOB`、`ASF`、`RM`、`RMVB`）；Windows 内置 PyAV 自动快速重封装 / 转码兜底，macOS 内置 `VideoCompatibilityBridge`（FFmpeg/FFprobe 首帧、元数据与兼容转码缓存）。
- **双端视频音量调节**：在视频播放控制栏静音按钮旁新增可视化音量滑块，并持久化音量大小与静音状态。
- **macOS 界面细节精修**：去除标题栏副标题与欢迎页默认 Slogan，重构信息面板（`InspectorView`）悬浮停靠坐标与宽高上限（位于顶栏之下、底栏与视频控制条之上，248–296pt 自适应宽度、112pt 紧凑预览图与双列排版），避免遮挡控制条或溢出窗口。

## v1.11.11
- 修复 Windows 11 首页与无边框透明窗体右上角系统原生最小化/最大化/关闭重影与自绘图标重叠的问题（在应用 DWM 亚克力透明前清除 `WS_SYSMENU` 原生标题栏按钮残影并保留原生圆角与窗口管理）。
- 同步修复 macOS 端同类交互与索引问题：打开图片/文件夹、点选底部缩略图及关闭弹窗后自动恢复画布焦点，支持立即使用 `←` / `→` 方向键切图；持久化底部缩略图栏开关状态并避免无图时按钮误亮；欢迎页突出唯一主按钮「打开图片」；打开大文件夹优先定位首图并在后台递归索引全部子文件夹，同时修复递归模式下的文件夹权限弹窗传递。

## v1.11.10
- 恢复 Windows 端「打开文件夹」使用系统原生目录选择器，避免非原生自定义文件弹窗排版重叠问题。
- 优化 Windows 端键盘焦点管理：打开图片/文件夹、关闭画廊或点击底部缩略图后焦点即时停留在画布上，无需先点击画面即可直接使用 `←` / `→` 方向键切换照片。
- 修复 Windows 端底部缩略图状态同步问题：异步解码完成及切换目录后自动同步展开并刷新可见缩略图，解决工具栏图标亮起但未显示缩略图条的情况，并优化剪贴板纯图打开状态与路径大小写匹配。
- 调整 Windows 端欢迎首页布局：突出唯一主按钮「打开图片」，将「打开文件夹」归位为次级子选项与「关联图片格式 / 设为系统默认」并列展示。
- 优化 Windows 端大文件夹与嵌套目录打开体验：打开文件夹后快速定位首图并发起后台递归索引，无需卡顿即可先看首图并自动索引全部子文件夹图片与视频。

## v1.11.9
- 新增 Windows 端苹果相册风格视频进度条：支持 12 格胶片缩略图轨道、悬停及拖拽顶部实时浮窗缩略图预览、拖动自动伸展加高以便逐帧精准控制；接入异步追赶解码与 libswscale 快速缩放，大幅提升缩略图加载与视频拖拽流畅度。
- 修复 Windows 端底部缩略图栏与网格画廊中视频无法显示缩略图的问题，智能避开黑屏片头并绘制清晰播放徽章与时长标签。
- 新增 Windows 端多窗口「打开方式」选项（默认「不同文件夹新建窗口」）：打开其他文件夹图片/视频时自动新建独立 WhiteSee 窗口，同文件夹复用当前窗口，可在设置或菜单切换。
- 优化 Windows 端右键菜单结构：收拢冗长单层列表为清晰的二级分类菜单（文件与打开、截取当前画面帧、视图与缩放、编辑与转换、效率工具、面板与浏览、系统与更新）。
- 修复 Windows 端开启底部缩略图后重启 App 仅按钮高亮却不显示缩略图的问题，完整记忆上次状态并同步展示。
- 重构 Windows 端「偏好设置」界面为 Mac 同款左大类侧栏 + 右详情双栏设计，分栏管理外观毛玻璃、工具栏、多窗口浏览、幻灯片、贴图快捷键、格式关联、软件更新与关于。
- 全面消除 Windows 端渲染毛边：图片缩小启用多级 Mipmap 抗锯齿金字塔、圆形切图钮与浮层面板改用高精度矢量抗锯齿绘制、直方图升级 256 阶平滑曲线。
- 整体视觉向 Mac 端看齐：Windows 11 / 10 启用原生 DWM Acrylic 毛玻璃窗体与画布内透视模糊叠层，统一深黑曜石暗色玻璃色调并支持开关与透明度调节。

## v1.11.8
- 修复 Windows 端「打开文件夹」对话框内不显示受支持图片与视频文件的问题：替换为深色主题媒体文件夹选择器，进入目录即可直接看到支持的图片、动图、实况及视频文件并过滤无关文件；支持点击「选择文件夹」或直接双击具体文件打开。
- 修复 Windows 端从首页直接打开文件夹时未同步初始化底部缩略图与导航按钮状态的问题。

## v1.11.7
- 优化 macOS 自动隐藏模式下沿缩略图唤出灵敏度：将图片触发区域放宽至 `96pt`、视频触发区域放宽至 `48pt`，并放宽非上移微抖容错，从 App 内部自然下移即可轻松唤出，同时仍保留屏蔽从程序坞向上滑入的防误触保护。
- 彻底修复 macOS 长视频后半段不显示、缩略图全部重复及点击后半段播不动的问题：移除双向 `.positiveInfinity` 容差（改用按片断严格有界的关键帧容差），按视频轨实际 `timeRange` 与 `seekableTimeRanges` 修正总时长，恢复平滑缓冲等待并区分进度条单击定位与拖拽拉长。

## v1.11.6
- 优化 macOS 长视频预览与进度条拖拽性能：改用关键帧直跳追赶式 `AVPlayer` 定位、独立预览解码循环与分桶帧缓存，彻底解决长视频拖到后段静止卡死与预览加载缓慢问题；胶片轨道改为流式逐帧加载，底部视频缩略图同样切换为关键帧秒解。
- 修复 macOS 在固定缩略图与自动隐藏缩略图切换画面占比时闪现白边的问题：非透明图与视频不再绘制亮白透明棋盘格，透明图缩放动画期间锁定棋盘格不溢出边界，并同步画布 `CALayer` 与窗口背景色。
- 新增 macOS 全局悬浮按钮功能注释气泡：鼠标停留在顶栏、底栏、视频控制条、翻页及侧边切图按钮上时，自动在无遮挡浮层显示清晰的功能说明与快捷键提示，并新增按钮悬停反馈。

## v1.11.5
- macOS 文件夹实时同步：浏览期间往当前文件夹新增或删除图片/视频时自动同步刷新列表，不打断当前看图与视频播放。
- macOS 苹果相册风格视频进度条：胶片缩略图轨道在拖动时自动拉长加高以便精准逐帧操控，并在指针上方悬浮显示当前画面实时缩略图与帧号。
- macOS 默认打开方式升级为「不同文件夹新建窗口」：打开同文件夹图片复用当前窗口，打开其他文件夹文件自动新建 WhiteSee 窗口（可在设置中切换）。
- 修复 macOS 设置左侧栏在弹窗/失焦或文件关联过程中偶发变灰无法点击的问题，新增一键停止与切换自动取消。
- 全面排查并加固 macOS 防闪退：修复实况字节未对齐读取、0 尺寸图片/PDF 除零、播放器观察器线程释放、视频步进异常、缓存淘汰及导出强制解包隐患。
- 新增专业级视频详情信息并严格区分各类媒体格式：右上角详情按钮与侧栏按格式展示「视频信息 / 实况照片信息 / 动图信息 / 文档信息 / 图片信息」，完整呈现编码 FourCC、分辨率等级、帧率、码率、色域/HDR/位深、音频流与 GPS，工具栏、右键菜单与导出选项按格式隔离不混淆。

## v1.11.4
- 统一 macOS 全局偏黑毛玻璃色调（深黑玻璃质感取代偏灰底色，修复停靠模式下顶部栏与主画面色差）。
- 修复 macOS 仅允许指针从 App 内部向下移动到下沿时触发底部缩略图，避免从屏幕外/程序坞滑入时误触弹出。
- 放慢 macOS 缩略图、上下栏唤起以及画布适配缩放的过渡动画节奏（`0.34s` 柔和缓动）。
- macOS 端新增左右边缘隐藏式切图悬浮按钮，鼠标靠近左/右两侧自动浮现，其余时刻完全隐藏不遮挡图片。

## v1.11.3
- 统一 macOS 主页面与上下栏的毛玻璃和深浅配色，消除切页色差。
- 修复 macOS 自动隐藏模式下，鼠标点击悬浮视频控制条易误触底部缩略图弹出导致位移的问题。
- 升级双端「应用内热更新」机制：支持在 App 内直接静默下载、自动替换旧版并重启拉起新版（仅只读路径或拒绝授权等需手动情况回退向导）。

## v1.11.2
- 新增双端统一「软件更新」弹窗，自动过滤 GitHub Release HTML 下载表格并在弹窗内清晰展示本次更新内容。
- 已升级到最新版或点击检查更新已是最新时，更新弹窗仍可直接查看当前版本的「本次更新内容」。
- 双端「设置」新增独立「软件更新」面板（macOS 独立侧栏页、Windows 独立设置卡片），支持一键「检查更新…」「查看本次更新内容」及恢复已忽略版本。
- 更新弹窗与设置双向同步内置「自动检查更新」与「不提示更新」开关；开启「不提示更新」后不再自动弹窗提醒，仍可随时手动检查更新。
- 修复 macOS 在设置页面点击检查更新时被弹窗层级遮挡，以及 Windows 设置内检查已是最新时反馈不够直观的问题。

## v1.11.1
- 增强 macOS 端毛玻璃通透感，停靠栏使用系统背后透视毛玻璃材质，悬浮栏改用更轻薄的超薄毛玻璃材质。
- 为 macOS 自动隐藏上/下/右沿唤起与缩略图切换补全顺滑的滑动渐隐及画布自适应缩放过渡动画。
- 修正 macOS 固定上下栏模式同时预留上栏与下栏高度并居中动画适配，自动隐藏悬停则不缩小原图。
- 将 Windows 端信息栏与直方图调整为仅当次会话开启，修复再次打开可能空白无数据的问题。

## v1.11.0
- Windows 修复高倍缩放边界跳变抖动并支持 60fps 阻尼平滑缩放、底部缩略图拖动调整宽度及自适应信息/直方图侧栏。
- 双端新增 Apple 实况照片（Live Photo）与常见视频播放，支持按帧/按秒步进与一键截取当前画面帧。
- 双端新增图片、视频与实况照片格式互转及批量缩放转换，并加入应用内检查更新与一键安装/替换能力。
