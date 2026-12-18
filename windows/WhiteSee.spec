# -*- mode: python ; coding: utf-8 -*-
from PyInstaller.utils.hooks import collect_dynamic_libs
from PyInstaller.utils.hooks import collect_submodules

binaries = []
hiddenimports = [
    'picview.ui.assoc_dialog',
    'picview.core.crop_engine',
    'picview.core.media_engine',
    'picview.core.updater',
    'picview.ui.crop_bar',
    'picview.ui.export_dialog',
    'picview.ui.video_bar',
    'picview.ui.update_dialog',
    'PySide6.QtMultimedia',
    'PySide6.QtMultimediaWidgets',
    'pillow_heif',
    'rawpy',
    'psd_tools',
    'send2trash',
    'numpy',
    'PIL.ExifTags',
]
binaries += collect_dynamic_libs('winrt')
binaries += collect_dynamic_libs('pillow_heif')
binaries += collect_dynamic_libs('rawpy')
binaries += collect_dynamic_libs('av')
hiddenimports += collect_submodules('winrt')
hiddenimports += collect_submodules('av')


a = Analysis(
    ['main.py'],
    pathex=[],
    binaries=binaries,
    datas=[('assets/app_icon_256.png', 'assets'), ('assets/whitesee.ico', 'assets')],
    hiddenimports=hiddenimports,
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=['PySide6.QtWebEngineCore', 'PySide6.QtWebEngineWidgets', 'PySide6.QtQml', 'PySide6.QtQuick', 'PySide6.QtPdf', 'PySide6.Qt3DCore', 'PySide6.QtSql', 'PySide6.QtTest', 'tkinter'],
    noarchive=False,
    optimize=0,
)
pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name='WhiteSee',
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=True,
    console=False,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
    version='version_info.txt',
    icon=['assets/whitesee.ico'],
)
coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=True,
    upx_exclude=[],
    name='WhiteSee',
)
