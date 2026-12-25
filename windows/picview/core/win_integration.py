"""Windows DWM styling, Recycle Bin delete, Explorer reveal, and full HKCU WhiteSee file associations."""

from __future__ import annotations

import ctypes
import os
import subprocess
import sys
import winreg
from pathlib import Path

from .folder_scanner import SUPPORTED_EXTENSIONS, VIDEO_EXTENSIONS

APP_NAME = "WhiteSee"
PROG_ID = "WhiteSee.ImageFile"
VIDEO_PROG_ID = "WhiteSee.VideoFile"

# Categorized media extensions for user-friendly selection UI
FORMAT_GROUPS: list[tuple[str, str, list[str]]] = [
    (
        "common",
        "常见图片格式",
        [".jpg", ".jpeg", ".jpe", ".jfif", ".png", ".apng", ".webp", ".gif", ".bmp", ".dib", ".ico", ".cur"],
    ),
    (
        "modern",
        "现代 / 矢量 / 印刷格式",
        [".heic", ".heif", ".avif", ".svg", ".svgz", ".tif", ".tiff", ".qoi", ".tga", ".ppm", ".pgm", ".pbm", ".pnm"],
    ),
    (
        "video",
        "视频与实况格式",
        [
            ".mp4", ".mov", ".m4v", ".mkv", ".webm", ".avi", ".wmv",
            ".flv", ".f4v", ".ts", ".mts", ".m2ts", ".mpg", ".mpeg",
            ".3gp", ".3g2", ".ogv", ".vob", ".asf", ".rm", ".rmvb",
        ],
    ),
    (
        "pro",
        "设计稿与相机 RAW 格式",
        [
            ".psd", ".psb",
            ".cr2", ".cr3", ".nef", ".nrw", ".arw", ".srf", ".sr2",
            ".dng", ".raf", ".orf", ".rw2", ".pef", ".srw", ".erf",
            ".kdc", ".dcr", ".mrw", ".x3f", ".3fr", ".iiq",
        ],
    ),
]

KEY_CHECK_EXTENSIONS = [".jpg", ".png", ".webp", ".gif", ".bmp", ".heic", ".mp4", ".mov"]

# Windows DWM attributes
DWMWA_USE_IMMERSIVE_DARK_MODE = 20
DWMWA_WINDOW_CORNER_PREFERENCE = 33
DWMWA_BORDER_COLOR = 34
DWMWA_SYSTEMBACKDROP_TYPE = 38
DWMWCP_DONOTROUND = 1
DWMWCP_ROUND = 2
DWMSBT_AUTO = 0
DWMSBT_NONE = 1
DWMSBT_MAINWINDOW = 2
DWMSBT_TRANSIENTWINDOW = 3
DWMSBT_TABBEDWINDOW = 4
DWMWA_COLOR_NONE = 0xFFFFFFFE

_WCA_ACCENT_POLICY = 19
_ACCENT_DISABLED = 0
_ACCENT_ENABLE_ACRYLICBLURBEHIND = 4
_GWL_STYLE = -16
_WS_SYSMENU = 0x00080000
_SWP_FRAME_FLAGS = 0x0001 | 0x0002 | 0x0004 | 0x0010 | 0x0020


class _MARGINS(ctypes.Structure):
    _fields_ = [
        ("cxLeftWidth", ctypes.c_int),
        ("cxRightWidth", ctypes.c_int),
        ("cyTopHeight", ctypes.c_int),
        ("cyBottomHeight", ctypes.c_int),
    ]


class _ACCENT_POLICY(ctypes.Structure):
    _fields_ = [
        ("AccentState", ctypes.c_uint32),
        ("AccentFlags", ctypes.c_uint32),
        ("GradientColor", ctypes.c_uint32),
        ("AnimationId", ctypes.c_uint32),
    ]


class _WINDOWCOMPOSITIONATTRIBDATA(ctypes.Structure):
    _fields_ = [
        ("Attribute", ctypes.c_int),
        ("Data", ctypes.POINTER(_ACCENT_POLICY)),
        ("SizeOfData", ctypes.c_size_t),
    ]


def is_windows_11() -> bool:
    """Return True on Windows 11 (build >= 22000)."""
    if sys.platform != "win32":
        return False
    try:
        return sys.getwindowsversion().build >= 22000
    except Exception:
        return False


def _set_win10_acrylic(hwnd: int, enabled: bool, abgr_tint: int = 0x990D0B0A) -> None:
    try:
        user32 = ctypes.windll.user32
        fn = getattr(user32, "SetWindowCompositionAttribute", None)
        if fn is None:
            return
        policy = _ACCENT_POLICY(
            _ACCENT_ENABLE_ACRYLICBLURBEHIND if enabled else _ACCENT_DISABLED,
            2 if enabled else 0,
            abgr_tint if enabled else 0,
            0,
        )
        data = _WINDOWCOMPOSITIONATTRIBDATA(
            _WCA_ACCENT_POLICY,
            ctypes.pointer(policy),
            ctypes.sizeof(policy),
        )
        fn(ctypes.c_void_p(hwnd), ctypes.byref(data))
    except Exception:
        pass


def apply_windows_dwm_style(
    hwnd: int,
    rounded: bool = True,
    border_color_bgr: int | None = None,
    backdrop: str = "acrylic",
    hide_caption_buttons: bool = False,
) -> None:
    """Apply Windows 11 native rounded corners, dark mode, subtle border, and DWM Acrylic backdrop."""
    if sys.platform != "win32" or not hwnd:
        return
    try:
        if hide_caption_buttons:
            user32 = ctypes.windll.user32
            user32.GetWindowLongW.argtypes = [ctypes.c_void_p, ctypes.c_int]
            user32.GetWindowLongW.restype = ctypes.c_long
            user32.SetWindowLongW.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_long]
            user32.SetWindowLongW.restype = ctypes.c_long
            user32.SetWindowPos.argtypes = [
                ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_uint
            ]
            user32.SetWindowPos.restype = ctypes.c_int
            style = user32.GetWindowLongW(hwnd, _GWL_STYLE)
            if style & _WS_SYSMENU:
                user32.SetWindowLongW(hwnd, _GWL_STYLE, style & ~_WS_SYSMENU)
                user32.SetWindowPos(hwnd, None, 0, 0, 0, 0, _SWP_FRAME_FLAGS)
        dwmapi = ctypes.windll.dwmapi
        dwmapi.DwmSetWindowAttribute.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32]
        dwmapi.DwmSetWindowAttribute.restype = ctypes.c_long
        dwmapi.DwmExtendFrameIntoClientArea.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        dwmapi.DwmExtendFrameIntoClientArea.restype = ctypes.c_long
        dark = ctypes.c_int(1)
        dwmapi.DwmSetWindowAttribute(
            hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ctypes.byref(dark), ctypes.sizeof(dark)
        )
        corner = ctypes.c_int(DWMWCP_ROUND if rounded else DWMWCP_DONOTROUND)
        dwmapi.DwmSetWindowAttribute(
            hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, ctypes.byref(corner), ctypes.sizeof(corner)
        )
        bcol = border_color_bgr if border_color_bgr is not None else (0x0034312E if rounded else DWMWA_COLOR_NONE)
        color = ctypes.c_uint32(bcol)
        dwmapi.DwmSetWindowAttribute(
            hwnd, DWMWA_BORDER_COLOR, ctypes.byref(color), ctypes.sizeof(color)
        )
        if backdrop == "acrylic":
            margins = _MARGINS(-1, -1, -1, -1)
            dwmapi.DwmExtendFrameIntoClientArea(hwnd, ctypes.byref(margins))
            bd = ctypes.c_int(DWMSBT_TRANSIENTWINDOW)
            hr = dwmapi.DwmSetWindowAttribute(
                hwnd, DWMWA_SYSTEMBACKDROP_TYPE, ctypes.byref(bd), ctypes.sizeof(bd)
            )
            if hr != 0:
                _set_win10_acrylic(hwnd, True)
        elif backdrop == "none":
            bd = ctypes.c_int(DWMSBT_NONE)
            hr = dwmapi.DwmSetWindowAttribute(
                hwnd, DWMWA_SYSTEMBACKDROP_TYPE, ctypes.byref(bd), ctypes.sizeof(bd)
            )
            if hr != 0:
                _set_win10_acrylic(hwnd, False)
    except Exception:
        pass


def reveal_in_explorer(path: str) -> bool:
    """Open Windows Explorer and select the given file."""
    if not path or not os.path.exists(path):
        return False
    try:
        subprocess.Popen(["explorer", "/select,", os.path.normpath(path)])
        return True
    except Exception:
        return False


def move_to_recycle_bin(path: str) -> tuple[bool, str]:
    """Safely send a file to the Windows Recycle Bin."""
    if not path or not os.path.exists(path):
        return False, "文件不存在"
    try:
        from send2trash import send2trash

        send2trash(os.path.normpath(path))
        return True, ""
    except Exception as exc:
        return False, str(exc)


def _resolve_executable_and_icon() -> tuple[str, str, str]:
    """Return (exe_path, launch_command, icon_spec) preferring packaged WhiteSee.exe."""
    if getattr(sys, "frozen", False):
        exe = os.path.normpath(sys.executable)
        return exe, f'"{exe}" "%1"', f'"{exe}",0'

    proj_root = Path(__file__).resolve().parents[2]
    packaged_candidates = [
        proj_root.parent / "WhiteSee" / "WhiteSee.exe",
        proj_root / "dist" / "WhiteSee" / "WhiteSee.exe",
        proj_root / "dist" / "WhiteSee.exe",
    ]
    for cand in packaged_candidates:
        if cand.exists():
            exe = os.path.normpath(str(cand))
            return exe, f'"{exe}" "%1"', f'"{exe}",0'

    py_exe = Path(sys.executable)
    pyw = py_exe.with_name("pythonw.exe")
    runner = os.path.normpath(str(pyw if pyw.exists() else py_exe))
    entry = os.path.normpath(str(proj_root / "main.py"))
    ico_file = proj_root / "assets" / "whitesee.ico"
    icon_spec = f'"{os.path.normpath(str(ico_file))}",0' if ico_file.exists() else f'"{runner}",0'
    return runner, f'"{runner}" "{entry}" "%1"', icon_spec


def _notify_shell_assoc_changed() -> None:
    try:
        SHCNE_ASSOCCHANGED = 0x08000000
        SHCNF_IDLIST = 0x0000
        ctypes.windll.shell32.SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, None, None)
    except Exception:
        pass


def _delete_reg_tree(root: int, subkey: str) -> None:
    try:
        children: list[str] = []
        with winreg.OpenKey(root, subkey, 0, winreg.KEY_ALL_ACCESS) as key:
            idx = 0
            while True:
                try:
                    children.append(winreg.EnumKey(key, idx))
                    idx += 1
                except OSError:
                    break
        for child in children:
            _delete_reg_tree(root, f"{subkey}\\{child}")
        winreg.DeleteKey(root, subkey)
    except OSError:
        pass


def _cleanup_legacy_picview() -> None:
    """Remove any old PicView registry entries so Open With has no duplicate/Python entries."""
    _delete_reg_tree(winreg.HKEY_CURRENT_USER, r"Software\Classes\SystemFileAssociations\image\shell\PicView")
    _delete_reg_tree(winreg.HKEY_CURRENT_USER, r"Software\Classes\Directory\shell\PicView")
    _delete_reg_tree(winreg.HKEY_CURRENT_USER, r"Software\Classes\PicView.ImageFile")
    for ext in SUPPORTED_EXTENSIONS:
        for base in (
            rf"Software\Classes\{ext}\OpenWithProgids",
            rf"Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\{ext}\OpenWithProgids",
        ):
            try:
                with winreg.OpenKey(winreg.HKEY_CURRENT_USER, base, 0, winreg.KEY_SET_VALUE) as k:
                    winreg.DeleteValue(k, "PicView.ImageFile")
            except OSError:
                pass


def _prog_id_for_ext(ext: str) -> str:
    return VIDEO_PROG_ID if ext.lower() in VIDEO_EXTENSIONS else PROG_ID


def _ensure_open_with_list(ext: str, exe_label: str) -> None:
    """Add exe_label into Explorer FileExts/<ext>/OpenWithList so it immediately shows in '打开方式'."""
    owl_key = rf"Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\{ext}\OpenWithList"
    with winreg.CreateKey(winreg.HKEY_CURRENT_USER, owl_key) as k:
        existing: dict[str, str] = {}
        mru = ""
        idx = 0
        while True:
            try:
                name, val, _ = winreg.EnumValue(k, idx)
                idx += 1
                if name.lower() == "mrulist":
                    mru = str(val)
                elif len(name) == 1 and name.isalpha():
                    existing[name.lower()] = str(val)
            except OSError:
                break
        if any(v.lower() == exe_label.lower() for v in existing.values()):
            return
        letter = next((c for c in "abcdefghijklmnopqrstuvwxyz" if c not in existing), None)
        if letter:
            winreg.SetValueEx(k, letter, 0, winreg.REG_SZ, exe_label)
            if letter not in mru:
                winreg.SetValueEx(k, "MRUList", 0, winreg.REG_SZ, letter + mru)


def is_registered_to_current_exe() -> bool:
    """Check if WhiteSee is already registered in HKCU pointing to the exact current executable path."""
    if sys.platform != "win32":
        return True
    try:
        _, expected_cmd, _ = _resolve_executable_and_icon()
        for pid in (PROG_ID, VIDEO_PROG_ID):
            with winreg.OpenKey(
                winreg.HKEY_CURRENT_USER,
                rf"Software\Classes\{pid}\shell\open\command",
            ) as k:
                val, _ = winreg.QueryValueEx(k, "")
                if str(val).strip().lower() != expected_cmd.strip().lower():
                    return False
        with winreg.OpenKey(
            winreg.HKEY_CURRENT_USER,
            r"Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\.jpg\OpenWithProgids",
        ) as k:
            winreg.QueryValueEx(k, PROG_ID)
        return True
    except OSError:
        return False


def open_windows_default_apps_settings() -> bool:
    """Open Windows 10/11 Default Apps page directly targeting WhiteSee for 1-click UserChoice confirmation."""
    if sys.platform != "win32":
        return False
    # Try Windows 11 direct per-app Default Apps URI first (`Set default` button right at the top!)
    for uri in (
        f"ms-settings:defaultapps?registeredAppUser={APP_NAME}",
        "ms-settings:defaultapps",
    ):
        try:
            os.startfile(uri)
            return True
        except Exception:
            continue
    return False


def register_file_associations(
    extensions: list[str] | set[str] | None = None,
    set_default_progid: bool = True,
    open_windows_default_ui: bool = False,
) -> tuple[bool, str]:
    """Register HKCU OpenWith, Explorer context menu, RegisteredApplications, and selected image extensions."""
    if sys.platform != "win32":
        return False, "仅支持 Windows 系统"

    exts = sorted({e.lower() if e.startswith(".") else f".{e.lower()}" for e in (extensions or SUPPORTED_EXTENSIONS)})
    if not exts:
        return False, "请至少选择一种图片格式"

    try:
        _cleanup_legacy_picview()
        exe_path, cmd, icon_spec = _resolve_executable_and_icon()
        exe_name = os.path.basename(exe_path)
        exe_dir = os.path.dirname(exe_path)

        # 1. App Paths registration so Windows Shell resolves WhiteSee.exe from anywhere
        if exe_name.lower() == "whitesee.exe":
            app_paths_key = rf"Software\Microsoft\Windows\CurrentVersion\App Paths\{exe_name}"
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, app_paths_key) as k:
                winreg.SetValueEx(k, "", 0, winreg.REG_SZ, exe_path)
                winreg.SetValueEx(k, "Path", 0, winreg.REG_SZ, exe_dir)

        # 2. Right-click on any image or video file via SystemFileAssociations
        for media_kind in ("image", "video"):
            base_media = rf"Software\Classes\SystemFileAssociations\{media_kind}\shell\{APP_NAME}"
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, base_media) as k:
                winreg.SetValueEx(k, "", 0, winreg.REG_SZ, f"使用 {APP_NAME} 打开")
                winreg.SetValueEx(k, "Icon", 0, winreg.REG_SZ, icon_spec)
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, base_media + r"\command") as k:
                winreg.SetValueEx(k, "", 0, winreg.REG_SZ, cmd)

        # 3. Right-click on folders to browse all images & videos
        base_dir = rf"Software\Classes\Directory\shell\{APP_NAME}"
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, base_dir) as k:
            winreg.SetValueEx(k, "", 0, winreg.REG_SZ, f"使用 {APP_NAME} 浏览媒体")
            winreg.SetValueEx(k, "Icon", 0, winreg.REG_SZ, icon_spec)
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, base_dir + r"\command") as k:
            winreg.SetValueEx(k, "", 0, winreg.REG_SZ, cmd)

        # 4. ProgIDs for Images and Videos with full Application & FriendlyAppName metadata
        for pid, type_desc in ((PROG_ID, f"{APP_NAME} 图片"), (VIDEO_PROG_ID, f"{APP_NAME} 视频")):
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, rf"Software\Classes\{pid}") as k:
                winreg.SetValueEx(k, "", 0, winreg.REG_SZ, type_desc)
                winreg.SetValueEx(k, "FriendlyTypeName", 0, winreg.REG_SZ, type_desc)
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, rf"Software\Classes\{pid}\DefaultIcon") as k:
                winreg.SetValueEx(k, "", 0, winreg.REG_SZ, icon_spec)
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, rf"Software\Classes\{pid}\Application") as k:
                winreg.SetValueEx(k, "ApplicationName", 0, winreg.REG_SZ, APP_NAME)
                winreg.SetValueEx(k, "ApplicationDescription", 0, winreg.REG_SZ, f"{APP_NAME} 极简看图与视频播放")
                winreg.SetValueEx(k, "ApplicationCompany", 0, winreg.REG_SZ, APP_NAME)
                winreg.SetValueEx(k, "ApplicationIcon", 0, winreg.REG_SZ, icon_spec)
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, rf"Software\Classes\{pid}\shell\open") as k:
                winreg.SetValueEx(k, "FriendlyAppName", 0, winreg.REG_SZ, APP_NAME)
                winreg.SetValueEx(k, "Icon", 0, winreg.REG_SZ, icon_spec)
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, rf"Software\Classes\{pid}\shell\open\command") as k:
                winreg.SetValueEx(k, "", 0, winreg.REG_SZ, cmd)

        # 5. Applications\WhiteSee.exe entry + SupportedTypes
        app_exe_label = exe_name if exe_name.lower() == "whitesee.exe" else "WhiteSee.exe"
        app_key = rf"Software\Classes\Applications\{app_exe_label}"
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, app_key) as k:
            winreg.SetValueEx(k, "FriendlyAppName", 0, winreg.REG_SZ, APP_NAME)
            winreg.SetValueEx(k, "ApplicationCompany", 0, winreg.REG_SZ, APP_NAME)
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, app_key + r"\DefaultIcon") as k:
            winreg.SetValueEx(k, "", 0, winreg.REG_SZ, icon_spec)
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, app_key + r"\shell\open") as k:
            winreg.SetValueEx(k, "FriendlyAppName", 0, winreg.REG_SZ, APP_NAME)
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, app_key + r"\shell\open\command") as k:
            winreg.SetValueEx(k, "", 0, winreg.REG_SZ, cmd)
        _delete_reg_tree(winreg.HKEY_CURRENT_USER, app_key + r"\SupportedTypes")
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, app_key + r"\SupportedTypes") as k:
            for ext in exts:
                winreg.SetValueEx(k, ext, 0, winreg.REG_SZ, "")

        # 6. Official Windows 10/11 RegisteredApplications + Capabilities\FileAssociations
        cap_key = rf"Software\{APP_NAME}\Capabilities"
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, cap_key) as k:
            winreg.SetValueEx(k, "ApplicationName", 0, winreg.REG_SZ, APP_NAME)
            winreg.SetValueEx(k, "ApplicationDescription", 0, winreg.REG_SZ, f"{APP_NAME} 极简看图与视频播放")
            winreg.SetValueEx(k, "ApplicationIcon", 0, winreg.REG_SZ, icon_spec)
        _delete_reg_tree(winreg.HKEY_CURRENT_USER, cap_key + r"\FileAssociations")
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, cap_key + r"\FileAssociations") as k:
            for ext in exts:
                winreg.SetValueEx(k, ext, 0, winreg.REG_SZ, _prog_id_for_ext(ext))
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, r"Software\RegisteredApplications") as k:
            winreg.SetValueEx(k, APP_NAME, 0, winreg.REG_SZ, cap_key)

        # 7. Per-extension Classes\<ext>, OpenWithProgids, AND OpenWithList (read-only UserChoice respected)
        for ext in exts:
            pid = _prog_id_for_ext(ext)
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, rf"Software\Classes\{ext}") as k:
                if set_default_progid:
                    winreg.SetValueEx(k, "", 0, winreg.REG_SZ, pid)
            with winreg.CreateKey(
                winreg.HKEY_CURRENT_USER, rf"Software\Classes\{ext}\OpenWithProgids"
            ) as k:
                winreg.SetValueEx(k, pid, 0, winreg.REG_NONE, b"")

            fe_base = rf"Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\{ext}"
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, fe_base + r"\OpenWithProgids") as k:
                winreg.SetValueEx(k, pid, 0, winreg.REG_NONE, b"")
            _ensure_open_with_list(ext, app_exe_label)

        # 8. Refresh Shell MuiCache FriendlyAppName
        try:
            mui_key = r"Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\MuiCache"
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, mui_key) as k:
                winreg.SetValueEx(k, f"{exe_path}.FriendlyAppName", 0, winreg.REG_SZ, APP_NAME)
                winreg.SetValueEx(k, f"{exe_path}.ApplicationCompany", 0, winreg.REG_SZ, APP_NAME)
        except OSError:
            pass

        _notify_shell_assoc_changed()

        if open_windows_default_ui:
            open_windows_default_apps_settings()
            return (
                True,
                f"已关联 {len(exts)} 种图片格式！请在刚弹出的 Windows 默认应用页面点击「设为默认值」完成系统确认。",
            )
        return True, f"已成功关联 {len(exts)} 种图片格式并加入右键菜单与「打开方式」！"
    except Exception as exc:
        return False, f"关联失败: {exc}"


def register_context_menu_and_openwith() -> tuple[bool, str]:
    """Backward-compatible helper to register all supported formats into Open With & context menu."""
    return register_file_associations(
        extensions=SUPPORTED_EXTENSIONS,
        set_default_progid=True,
        open_windows_default_ui=False,
    )


def unregister_context_menu_and_openwith() -> tuple[bool, str]:
    """Remove all HKCU Explorer right-click menus, Open With entries, and file associations."""
    try:
        _cleanup_legacy_picview()
        _delete_reg_tree(winreg.HKEY_CURRENT_USER, rf"Software\Classes\SystemFileAssociations\image\shell\{APP_NAME}")
        _delete_reg_tree(winreg.HKEY_CURRENT_USER, rf"Software\Classes\SystemFileAssociations\video\shell\{APP_NAME}")
        _delete_reg_tree(winreg.HKEY_CURRENT_USER, rf"Software\Classes\Directory\shell\{APP_NAME}")
        _delete_reg_tree(winreg.HKEY_CURRENT_USER, rf"Software\Classes\{PROG_ID}")
        _delete_reg_tree(winreg.HKEY_CURRENT_USER, rf"Software\Classes\{VIDEO_PROG_ID}")
        _delete_reg_tree(winreg.HKEY_CURRENT_USER, r"Software\Classes\Applications\WhiteSee.exe")
        _delete_reg_tree(winreg.HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\App Paths\WhiteSee.exe")
        _delete_reg_tree(winreg.HKEY_CURRENT_USER, rf"Software\{APP_NAME}")
        try:
            with winreg.OpenKey(
                winreg.HKEY_CURRENT_USER,
                r"Software\RegisteredApplications",
                0,
                winreg.KEY_SET_VALUE,
            ) as k:
                winreg.DeleteValue(k, APP_NAME)
        except OSError:
            pass
        for ext in sorted(SUPPORTED_EXTENSIONS):
            for base in (
                rf"Software\Classes\{ext}\OpenWithProgids",
                rf"Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\{ext}\OpenWithProgids",
            ):
                for pid in (PROG_ID, VIDEO_PROG_ID):
                    try:
                        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, base, 0, winreg.KEY_SET_VALUE) as k:
                            winreg.DeleteValue(k, pid)
                    except OSError:
                        pass
            try:
                with winreg.OpenKey(
                    winreg.HKEY_CURRENT_USER,
                    rf"Software\Classes\{ext}",
                    0,
                    winreg.KEY_QUERY_VALUE | winreg.KEY_SET_VALUE,
                ) as k:
                    cur, _ = winreg.QueryValueEx(k, "")
                    if cur in (PROG_ID, VIDEO_PROG_ID):
                        winreg.SetValueEx(k, "", 0, winreg.REG_SZ, "")
            except OSError:
                pass
        _notify_shell_assoc_changed()
        return True, f"已移除 {APP_NAME} 所有格式关联与右键菜单。"
    except Exception as exc:
        return False, f"移除失败: {exc}"


def is_context_menu_registered() -> bool:
    try:
        with winreg.OpenKey(
            winreg.HKEY_CURRENT_USER,
            rf"Software\Classes\SystemFileAssociations\image\shell\{APP_NAME}",
        ):
            return True
    except OSError:
        return False


def get_default_viewer_status(extensions: list[str] | set[str] | None = None) -> tuple[bool, list[str], list[str]]:
    """Inspect Windows UserChoice / Classes for target extensions.

    Returns (is_registered_in_openwith, default_exts, non_default_exts).
    """
    reg_ok = is_context_menu_registered()
    default_exts: list[str] = []
    other_exts: list[str] = []
    targets = list(extensions) if extensions is not None else KEY_CHECK_EXTENSIONS

    for ext in targets:
        prog = ""
        try:
            with winreg.OpenKey(
                winreg.HKEY_CURRENT_USER,
                rf"Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\{ext}\UserChoice",
            ) as k:
                val, _ = winreg.QueryValueEx(k, "ProgId")
                prog = str(val)
        except OSError:
            try:
                with winreg.OpenKey(winreg.HKEY_CURRENT_USER, rf"Software\Classes\{ext}") as k:
                    val, _ = winreg.QueryValueEx(k, "")
                    prog = str(val)
            except OSError:
                prog = ""

        if "whitesee" in prog.lower():
            default_exts.append(ext)
        else:
            other_exts.append(ext)

    return reg_ok, default_exts, other_exts
