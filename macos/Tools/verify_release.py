#!/usr/bin/env python3
"""Verify packaged bytes and optionally stage the tested app into ~/Applications."""
from pathlib import Path
import argparse
import hashlib
import os
import plistlib
import shutil
import subprocess
import tempfile
import uuid
from app_hygiene import cleanup, unregister

parser = argparse.ArgumentParser()
parser.add_argument('release')
parser.add_argument('--install-local', action='store_true')
args = parser.parse_args()
project = Path(__file__).resolve().parents[1]
source = project / 'build/WhiteSee.app'
release = Path(args.release).resolve()
info = plistlib.loads((source / 'Contents/Info.plist').read_bytes())
version = info['CFBundleShortVersionString']
assert info['CFBundleName'] == 'WhiteSee' and info['CFBundleDisplayName'] == 'WhiteSee'
assert info['CFBundleExecutable'] == 'WhiteSee' and info['CFBundleIdentifier'] == 'local.baicai.yinglan'
stem = 'WhiteSee-' + version + '-macOS-Universal'
log = (project / 'build/最新自检记录.txt').read_text()
digest = hashlib.sha256((source / 'Contents/MacOS/WhiteSee').read_bytes()).hexdigest()
assert 'ALL TESTS PASSED' in log and 'Release executable SHA256 (before test bundle re-signing): ' + digest in log

def run(*args):
    return subprocess.check_output([str(a) for a in args], stderr=subprocess.STDOUT)

def read_plist(*args):
    data = run(*args)
    return plistlib.loads(data[data.index(b'<?xml'):data.index(b'</plist>') + len(b'</plist>')])

def manifest(app):
    return {str(p.relative_to(app)): hashlib.sha256(p.read_bytes()).hexdigest() for p in app.rglob('*') if p.is_file()}

expected = manifest(source)

def check_app(app):
    assert manifest(app) == expected, 'Application contents differ: ' + str(app)
    run('/usr/bin/codesign', '--verify', '--strict', app)
    assert set(run('/usr/bin/lipo', '-archs', app / 'Contents/MacOS/WhiteSee').decode().split()) == {'arm64', 'x86_64'}

check_app(source)
with tempfile.TemporaryDirectory(prefix='yinglan-validation-') as temp:
    expanded = Path(temp) / 'expanded'
    run('/usr/sbin/pkgutil', '--expand-full', release / (stem + '.pkg'), expanded)
    apps = list(expanded.rglob('WhiteSee.app'))
    assert len(apps) == 1
    check_app(apps[0])
    scripts = next(expanded.rglob('Scripts/migrate.zsh')).parent
    helpers = project / 'Tools/Installer'
    assert (scripts / 'migrate.zsh').read_bytes() == (helpers / 'migrate.zsh').read_bytes()
    wrapper = (helpers / 'preinstall').read_text().replace('@BUILD@', info['CFBundleVersion'])
    assert all((scripts / phase).read_text() == wrapper for phase in ('preinstall', 'postinstall'))
    import xml.etree.ElementTree as ET
    definition = ET.parse(expanded / 'Distribution')
    assert definition.find(".//pkg-ref[@id='local.baicai.yinglan.pkg']/must-close/app[@id='local.baicai.yinglan']") is not None
    print('PKG matches tested universal build', flush=True)

run('/usr/bin/hdiutil', 'verify', release / (stem + '.dmg'))
mounted = read_plist('/usr/bin/hdiutil', 'info', '-plist')
matching = [item for item in mounted.get('images', []) if item.get('image-path') == str(release / (stem + '.dmg'))]
assert len(matching) <= 1
attached = matching[0] if matching else read_plist('/usr/bin/hdiutil', 'attach', '-readonly', '-nobrowse', '-plist', release / (stem + '.dmg'))
mounts = [Path(entity['mount-point']) for entity in attached['system-entities'] if 'mount-point' in entity]
assert len(mounts) == 1
try:
    mount = mounts[0]
    pkg = release / (stem + '.pkg')
    assert (mount / pkg.name).read_bytes() == pkg.read_bytes()
    assert not list(mount.glob('*.app'))
    print('DMG contains the identical upgrade installer', flush=True)
finally:
    for mount in mounts:
        run('/usr/bin/hdiutil', 'detach', mount)

for line in (release / 'SHA256SUMS.txt').read_text().splitlines():
    expected_digest, name = line.split('  ', 1)
    assert hashlib.sha256((release / name).read_bytes()).hexdigest() == expected_digest
print('All release checksums verified', flush=True)

if args.install_local:
    applications = Path('/Applications')
    destination = applications / 'WhiteSee.app'
    helper = project / 'Tools/Installer/migrate.zsh'
    def migrate(phase):
        subprocess.run(['/bin/zsh', '-f', str(helper), phase, str(applications), str(Path.home()), info['CFBundleVersion']], check=True)
    migrate('preinstall')
    with tempfile.TemporaryDirectory(prefix='.whitesee-stage-', dir=applications) as temp:
        stage = Path(temp)
        staged_app = stage / 'WhiteSee.app'
        shutil.copytree(source, staged_app, symlinks=True)
        check_app(staged_app)
        backup = applications / ('.WhiteSee-backup-' + uuid.uuid4().hex + '.app')
        if destination.exists():
            destination.rename(backup)
        try:
            staged_app.rename(destination)
            check_app(destination)
        except Exception:
            if destination.exists():
                destination.rename(staged_app)
            if backup.exists():
                backup.rename(destination)
            raise
    migrate('postinstall')
    print('INSTALLED_VERSION', version, flush=True)
    print('INSTALLED_PATH', destination, flush=True)

shutil.copy2(project / 'build/最新自检记录.txt', release / '自检记录.txt')
shutil.copy2(project / 'Assets/WhiteSee-AppIcon.png', release / 'WhiteSee-AppIcon.png')
shutil.copy2(project / 'Assets/WhiteSee-图标生成说明.txt', release / '图标生成说明.txt')
fixtures = Path(next(line.removeprefix('FIXTURES ') for line in log.splitlines() if line.startswith('FIXTURES ')))
for name in ['切图-开始前.png', '切图-角落提示.png', '裁剪-透明留边.png', '裁剪-最小窗口.png', '裁剪-关闭网格.png', '裁剪-白底网格.png', '裁剪-黑底网格.png', '删除确认-取消高亮.png', '删除确认-删除高亮.png', '删除确认-浅色.png']:
    if (fixtures / name).exists():
        shutil.copy2(fixtures / name, release / name)
print('Validation evidence saved', flush=True)
for name in ['原图选字-局部文字.png', '原图选字-跨行色块.png', '主体提取-副窗口.png']:
    if (fixtures / name).exists():
        shutil.copy2(fixtures / name, release / name)
if args.install_local:
    cleanup(include_build=True)
    shutil.copy2(project / 'build/应用副本清理记录.json', release / '应用副本清理记录.json')
