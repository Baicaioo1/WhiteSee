# WhiteSee for Windows (v1.11.19)

一款专为 Windows 打造的极简现代看图软件，采用与 **macOS WhiteSee** 统一的蓝山卡片极简图标与暗黑毛玻璃交互美学。

## 核心特性

- **极简无边框沉浸看图与零闪烁直达打开**
  - 原生 Windows 11 圆角无边框窗口，支持拖动标题栏或未放大时的画布平滑移动窗口
  - 支持 **PotPlayer 风格工具栏自动隐藏**（默认启用：仅鼠标在照片内移动时显示，`Tab` 键可临时固定，也可切换为始终显示）
  - 鼠标中心平滑滚轮缩放（5% – 3200%），放大 ≥ 500% 自动切换像素近邻预览，≥ 1000% 显示像素网格
  - 支持左键、中键（滚轮按住）或双支持拖拽平移大图，裁剪模式下仍可用中键拖拽画布
- **非破坏性裁剪、去透明边与多格式导出 (`C` / `Ctrl+S` / `Ctrl+Shift+S`)**
  - `C` 进入交互式 8 手柄裁剪：支持 1:1 / 4:3 / 3:2 / 16:9 / 9:16 / 原图比例 / 自定义比例、像素尺寸输入、`方向键` 1px / `Shift+方向键` 10px 微调、九宫格辅助线
  - 一键 **去除外围完全透明边**（仅裁掉 alpha = 0 的外围空白，保留极淡半透明阴影，支持自定义留边像素）
  - `Ctrl+Z` 最多 12 步非破坏性撤销；`Ctrl+S` 导出图片副本（PNG / JPEG / WebP / TIFF / BMP / PDF，自动保留透明通道）
  - `Ctrl+Shift+S` 对当前浏览列表执行 **批量格式转换与等比缩放**，重名自动追加 `_副本`，绝不覆盖原图
- **桌面贴图 & 桌面便签 (`P` / `Ctrl+Alt+N`)**
  - `P` 将当前图片（含旋转/镜像/裁剪效果）钉在桌面最前端，支持滚轮缩放、`Ctrl+滚轮` 调节透明度
  - `Ctrl+Alt+N` 全局热键（及 `Ctrl+Shift+V`）一键将剪贴板图片钉为贴图，或将剪贴板文本/空白创建为可编辑的暖黄/深色桌面便签
- **多视图浏览、EXIF / 直方图 (`I`) 与离线 OCR (`O`)**
  - 支持 JPG / PNG / WebP / GIF / APNG / BMP / TIFF / ICO / SVG / HEIC / HEIF / AVIF / PSD / 相机 RAW 等 40+ 格式
  - 底部缩略图胶片条 (`T`) 与网格画廊 (`G`) 均支持右键上下文菜单（查看、新窗口打开、复制、定位文件、重命名、移至回收站）
  - 调用 Windows 系统内置 `Windows.Media.Ocr` 引擎 100% 离线提取图片文字
- **画布背景与 Windows 系统关联（无需管理员权限）**
  - 支持切换深色 / 浅灰 / 自定义画布背景色，透明棋盘格支持柔和浅灰 / 柔和深灰 / 经典对比及小/中/大三种格子密度
  - 欢迎页与设置页内置「格式关联与默认看图软件」管理器，一键写入当前用户 HKCU 注册表并直达系统默认应用页

## 快速运行与测试

```powershell
# 创建虚拟环境并安装依赖
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt

# 启动（或直接打开指定图片）
.\.venv\Scripts\python.exe main.py
.\.venv\Scripts\python.exe main.py "C:\path\to\photo.jpg"
```

## 常用快捷键

| 快捷键 | 功能 |
| :--- | :--- |
| `←` / `→` 或 `A` / `D` | 上一张 / 下一张 |
| `滚轮` / 按住中键拖动 | 平滑缩放 / 任意模式平移大图 |
| `双击图片` | 默认切换全屏；可切换为定点放大 / 1:1 |
| `1` / `0` | 1:1 原图 / 适应窗口 |
| `C` / `Enter` / `Esc` | 裁剪与去透明边 / 应用裁剪 / 取消 |
| `L` / `R` / `H` / `V` / `Ctrl+Z` | 旋转 / 镜像 / 撤销编辑 |
| `Ctrl+S` / `Ctrl+Shift+S` | 导出图片副本 / 批量格式转换与缩放 |
| `P` / `Ctrl+Alt+N` / `Ctrl+Shift+V` | 桌面贴图 / 全局剪贴板贴图或便签 |
| `O` / `I` / `T` / `G` / `Tab` | OCR / EXIF 直方图 / 胶片条 / 画廊 / 临时固定工具栏 |
| `Delete` / `,` / `Esc` | 移至回收站 / 设置 / 退出全屏或关闭 |

## 打包为独立 `.exe`

```powershell
.\.venv\Scripts\python.exe -m pip install pyinstaller
.\.venv\Scripts\python.exe -m PyInstaller --noconfirm WhiteSee.spec --distpath dist
```
