#!/usr/bin/env python3
"""Package the built universal app without user settings or local image files."""
from pathlib import Path
import hashlib
import plistlib
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

project = Path(__file__).resolve().parents[1]
app = project / 'build/WhiteSee.app'
info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
version = info['CFBundleShortVersionString']
assert info['CFBundleIdentifier'] == 'local.baicai.yinglan'
output = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else project / 'dist'
output.mkdir(parents=True, exist_ok=True)
stem = 'WhiteSee-' + version + '-macOS-Universal'
pkg = output / (stem + '.pkg')
dmg = output / (stem + '.dmg')
if pkg.exists() or dmg.exists():
    raise SystemExit('Output already exists; choose a fresh output directory.')

def run(*args):
    print('Running: ' + Path(args[0]).name, flush=True)
    subprocess.run([str(item) for item in args], check=True)

run('/usr/bin/codesign', '--verify', '--strict', app)
arches = subprocess.check_output(['/usr/bin/lipo', '-archs', str(app / 'Contents/MacOS/WhiteSee')], text=True).split()
assert set(arches) == {'arm64', 'x86_64'}, arches

readme = f'''WhiteSee {version} · Mac 通用内部测试版

适用电脑
macOS 15 或更新版本；同时支持 Apple 芯片（M 系列）与 Intel Mac。
无需安装 Xcode、Python 或其它开发工具。

安装与覆盖升级
退出正在运行的 WhiteSee 或映览，双击 PKG 按向导安装。使用 DMG 时，打开磁盘映像，双击里面的同一个 PKG。
安装位置为 /Applications/WhiteSee.app。升级会校验当前用户“应用程序”、桌面以及系统“应用程序”中的已知名称和应用标识，把旧副本保存到 ~/Library/Application Support/WhiteSee/升级备份，再修正已有的桌面链接。
同一用户的图片、偏好、快捷键和文件夹授权继续沿用。安装完成后可推出磁盘映像。

首次启动与文件授权
1. 从“应用程序”打开 WhiteSee。
2. 首次启动会显示使用引导，并打开 macOS 文件夹选择窗口。
3. 选择希望浏览的图片文件夹，点击“允许访问”。也可以取消，然后选择稍后设置。
4. 对桌面、文稿、下载目录、移动磁盘或网络卷，macOS 可能另外弹出隐私许可提示，请根据实际需要决定。
5. 在“设置 → 文件访问与授权”中，可重新选择目录、检查访问状态、重新运行首次引导，以及打开系统“文件与文件夹”设置。
6. 如果先前拒绝了系统许可，在“系统设置 → 隐私与安全性 → 文件与文件夹”中检查 WhiteSee 的权限，然后回到 App 重新选择目录。
7. 剪贴板贴图在使用时由 macOS 按需询问许可。“设置 → 贴图与剪贴板”提供系统许可状态、试用贴图和系统隐私设置入口；可以先复制测试图片或文字再试用。

权限边界
文字识别、主体提取和当前全局快捷键方案不要求辅助功能、录屏、麦克风或摄像头权限。
App 不能自行打开系统权限开关，也不会重置系统隐私数据库。
移除 App 内的文件夹记录只停止保存该目录；系统全局权限由系统设置管理。
从其他应用打开图片时，如果访问受限，窗口会显示图片所在的文件夹路径。点“授权此文件夹…”并在系统窗口确认，WhiteSee 会记住该目录并重试。只有单张图片可读时，仍可查看这张图。
所有目录记录和偏好保存在各自用户的电脑上；安装包不包含制作者的图片或授权记录。

内部测试签名状态
当前没有付费 Apple Developer 账号和 Developer ID 证书。
此包使用临时本地签名，没有 Apple 公证，不是免安全提示的正式发行版。
如果 macOS 显示无法验证开发者或阻止打开，请先确认安装包来自可信同事；按组织政策在“系统设置 → 隐私与安全性”中处理“仍要打开”，或联系 IT/制作者提供正式签名版。
不需要、也不建议关闭 Gatekeeper 或系统整体安全保护。受企业管理策略限制时，可能必须由 IT 批准。

使用要点
← → 切图；滚轮缩放；P 贴图；T 暂停/恢复原图选字；⌥⌘N 全局剪贴板贴图。
原图默认可直接拖选文字，选区显示半透明色块，右键“复制”或 ⌘C 复制任意几个字；支持跨行，⌘A 全选，Esc 清除选择。T 暂停/恢复选字，不自动展开侧栏。右键“查看识别全文…”可查看或编辑全文。
识别在本机后台完成，切图时取消旧任务并清除选区；未选文字不显示识别框，文字以外的区域仍可拖动图片。
主体提取结果显示紫色“主体提取 · 副窗口”标识和来源图片名，支持返回来源窗口、关闭副窗口。右键缩略图打开的独立副窗口也有对应标识。
顶部垃圾桶按钮或 ⌘⌫ 可将当前文件移到废纸篓，确认后执行，可在访达中恢复。
删除确认框跟随发起操作的图片窗口显示；默认蓝色选中“取消”，方向键或 Tab 切换，选中“移到废纸篓”时显示红色，回车执行当前选项，Esc 取消。关闭窗口会取消尚未确认的删除。
右键缩略图可查看大图、新窗口打开、复制文件或路径、访达定位、系统预览、重命名和移到废纸篓；操作针对右键点中的文件。
切图时保留上一张画面，新图准备好后整体替换；超过 300 毫秒才在角落显示小型加载提示。
自动预读前后各一张主图，缓存预算为 64–256 MB；快速连翻会取消已跳过的排队任务。大图、动画及特殊格式的实际等待取决于文件与存储设备。
在“设置 → 文件关联”可查看每种格式的当前默认应用，勾选格式后点“设为默认应用”。“选中常用图片”跳过已关联的格式，PDF、PSD、SVG 和相机原片须单独选择。macOS 如逐项询问，请按需确认。取消后停止后续更改。
在“设置 → 工具栏与边栏”开启自动隐藏。看图时鼠标靠近上、下边缘分别显示工具栏和底栏，有图片信息或文字侧栏时可从右边缘唤出。按 Tab 临时固定，再按恢复。上栏、底栏和缩略图栏的高度可分别调整或一键恢复。
鼠标移到顶部工具栏的下边缘、缩略图栏或底部状态栏的上边缘，出现上下箭头后按住左键拖动。松手记住高度，双击分隔线单独恢复该栏。自动隐藏时先把鼠标移到窗口边缘唤出对应栏。
在“设置 → 外观与画布”里可选择柔和浅灰、柔和深灰或经典棋盘格，格子大小分为小、中、大三档。默认使用柔和浅灰、中号。棋盘格仅在显示时衬托透明区域，不会改变照片或导出的 PNG。
在“设置 → 浏览操作 → 拖动大图”可选仅左键、仅中键或两者。默认左键、中键均可拖图。按住滚轮拖动大图，松开后可把指针移到其他细节继续缩放。文字上仍可用左键选字。
首页的“继续浏览”默认关闭。可在“设置 → 浏览操作 → 首页”开启。关闭时不读取或更新上次浏览的文件夹记录。
设置采用左侧分类、右侧内容的分栏布局。“设置 → 外观与画布”中支持纯色画布与图片透明区域棋盘格。
导出 PNG 保留透明底；旋转和裁剪等调整通过“导出副本”保存。
按 C 进入裁剪，支持拖动选区及 8 个边角调整点、常用和自定义比例、横竖切换、原尺寸像素输入。
裁剪栏“显示网格”可开关九宫格参考线并记住选择，不影响 PNG 透明棋盘。
网格和边框采用细白线加深色描边，便于在白底、黑底及透明棋盘上辨认。
“去透明边”保留半透明阴影，可设置原图范围内的留边，先预览再应用；方向键微调，Enter 应用，Esc 取消，⌘Z 撤销。
特殊 RAW、AI、PS、Sketch、HDR 与智能识别功能依系统、机型、文件内容和显示器能力而异。

卸载
退出 WhiteSee 后，将 /Applications/WhiteSee.app 移到废纸篓。
本安装包不安装后台守护进程、登录项或额外服务，不会更改全局隐私设置。
'''
(output / '安装与授权说明.txt').write_text(readme, encoding='utf-8')

with tempfile.TemporaryDirectory(prefix='yinglan-release-', dir=project / 'build') as temp:
    work = Path(temp)
    root = work / 'payload'
    payload_app = root / 'Applications/WhiteSee.app'
    payload_app.parent.mkdir(parents=True)
    shutil.copytree(app, payload_app, symlinks=True)
    components = [{'RootRelativeBundlePath': 'Applications/WhiteSee.app', 'BundleIsRelocatable': False, 'BundleIsVersionChecked': True, 'BundleHasStrictIdentifier': True, 'BundleOverwriteAction': 'upgrade'}]
    component_plist = work / 'components.plist'
    component_plist.write_bytes(plistlib.dumps(components))
    scripts = work / 'scripts'
    scripts.mkdir()
    helpers = project / 'Tools/Installer'
    shutil.copy2(helpers / 'migrate.zsh', scripts / 'migrate.zsh')
    wrapper = (helpers / 'preinstall').read_text().replace('@BUILD@', info['CFBundleVersion'])
    for phase in ('preinstall', 'postinstall'):
        script = scripts / phase
        script.write_text(wrapper)
        script.chmod(0o755)
    payload_pkg = work / 'WhiteSeePayload.pkg'
    run('/usr/bin/pkgbuild', '--root', root, '--component-plist', component_plist, '--scripts', scripts, '--identifier', 'local.baicai.yinglan.pkg', '--version', version, '--install-location', '/', '--ownership', 'recommended', payload_pkg)
    requirements = work / 'requirements.plist'
    requirements.write_bytes(plistlib.dumps({'os': ['15.0'], 'arch': ['arm64', 'x86_64']}))
    distribution = work / 'Distribution.xml'
    run('/usr/bin/productbuild', '--synthesize', '--product', requirements, '--package', payload_pkg, distribution)
    document = ET.parse(distribution)
    top = document.getroot()
    close = ET.SubElement(ET.SubElement(top, 'pkg-ref', {'id': 'local.baicai.yinglan.pkg'}), 'must-close')
    ET.SubElement(close, 'app', {'id': info['CFBundleIdentifier']})
    title = ET.Element('title'); title.text = 'WhiteSee ' + version + '（内部测试版）'; top.insert(0, title)
    ET.SubElement(top, 'domains', {'enable_anywhere': 'false', 'enable_currentUserHome': 'false', 'enable_localSystem': 'true'})
    ET.SubElement(top, 'welcome', {'file': 'Welcome.html', 'mime-type': 'text/html'})
    ET.SubElement(top, 'readme', {'file': 'Readme.html', 'mime-type': 'text/html'})
    resources = work / 'Resources'; resources.mkdir()
    welcome = f'''<!doctype html><html lang="zh-CN"><meta charset="utf-8"><body style="font:14px -apple-system;line-height:1.65;padding:16px"><h1>WhiteSee {version}</h1><p>看图、桌面贴图、文字识别与透明 PNG 检查。</p><p>兼容 Apple 芯片与 Intel，要求 macOS 15 或更新版本。</p><p>安装到“应用程序”后，首次打开会引导选择图片文件夹；可在设置中重新授权。</p><p><b>这是未经过 Apple 公证的内部测试版。</b></p></body></html>'''
    import html
    (resources / 'Welcome.html').write_text(welcome, encoding='utf-8')
    (resources / 'Readme.html').write_text('<!doctype html><meta charset="utf-8"><pre style="font:12px -apple-system;white-space:pre-wrap;line-height:1.6;padding:12px">' + html.escape(readme) + '</pre>', encoding='utf-8')
    document.write(distribution, encoding='utf-8', xml_declaration=True)
    run('/usr/bin/productbuild', '--distribution', distribution, '--package-path', work, '--resources', resources, '--identifier', 'local.baicai.yinglan.installer', '--version', version, pkg)
    image_root = work / 'DMG'
    image_root.mkdir()
    shutil.copy2(pkg, image_root / pkg.name)
    (image_root / '安装与授权说明.txt').write_text(readme, encoding='utf-8')
    run('/usr/bin/hdiutil', 'create', '-volname', 'WhiteSee ' + version + ' 内部测试', '-srcfolder', image_root, '-fs', 'HFS+', '-format', 'UDZO', '-imagekey', 'zlib-level=1', dmg)

checksums = '\n'.join(hashlib.sha256(path.read_bytes()).hexdigest() + '  ' + path.name for path in [dmg, pkg]) + '\n'
(output / 'SHA256SUMS.txt').write_text(checksums, encoding='utf-8')
print('PACKAGES_READY ' + str(output), flush=True)
