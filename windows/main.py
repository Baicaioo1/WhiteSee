"""WhiteSee for Windows — Ultra-fast cold startup & single-instance Explorer handoff."""

from __future__ import annotations

import ctypes
import faulthandler
import os
import sys
import threading

SINGLE_INSTANCE_KEY = "WhiteSee_SingleInstance_IPC_v1"
PIPE_PATH = rf"\\.\pipe\{SINGLE_INSTANCE_KEY}"


def _install_crash_handlers() -> None:
    """Enable rotating crash log for uncaught Python exceptions and C/C++ faults."""
    try:
        from picview.core.config import get_config_dir

        log_path = get_config_dir() / "crash.log"
        if log_path.exists() and log_path.stat().st_size > 1024 * 1024:
            bak = log_path.with_suffix(".log.bak")
            try:
                if bak.exists():
                    bak.unlink()
                log_path.rename(bak)
            except OSError:
                pass
        fp = open(log_path, "a", encoding="utf-8", buffering=1)
        try:
            faulthandler.enable(file=fp)
        except Exception:
            pass

        orig_sys_hook = sys.excepthook

        def _sys_hook(exc_type, exc_val, exc_tb) -> None:
            import traceback

            try:
                fp.write("\n=== Uncaught Exception ===\n")
                traceback.print_exception(exc_type, exc_val, exc_tb, file=fp)
                fp.flush()
            except Exception:
                pass
            orig_sys_hook(exc_type, exc_val, exc_tb)

        sys.excepthook = _sys_hook

        def _thread_hook(args: threading.ExceptHookArgs) -> None:
            import traceback

            try:
                fp.write(f"\n=== Thread Exception ({getattr(args.thread, 'name', '')}) ===\n")
                traceback.print_exception(args.exc_type, args.exc_value, args.exc_traceback, file=fp)
                fp.flush()
            except Exception:
                pass

        threading.excepthook = _thread_hook
    except Exception:
        pass


def _extract_initial_path(argv: list[str]) -> str | None:
    for arg in argv[1:]:
        cand = arg.strip().strip('"')
        if cand and not cand.startswith("-") and os.path.exists(cand):
            return os.path.abspath(cand)
    return None


def _has_running_instance() -> bool:
    """0.005ms Win32 kernel check — avoids importing QtNetwork on cold start when no instance exists."""
    if sys.platform != "win32":
        return False
    try:
        return bool(ctypes.windll.kernel32.WaitNamedPipeW(PIPE_PATH, 0))
    except Exception:
        return False


def main() -> int:
    _install_crash_handlers()
    if sys.platform == "win32":
        try:
            ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID("WhiteSee.ImageViewer.1")
            ctypes.windll.user32.SetForegroundWindow.argtypes = [ctypes.c_void_p]
            ctypes.windll.user32.SetForegroundWindow.restype = ctypes.c_int
        except Exception:
            pass

    if "--register-silent" in sys.argv:
        from picview.core.win_integration import register_context_menu_and_openwith

        register_context_menu_and_openwith()
        return 0
    if "--unregister-silent" in sys.argv:
        from picview.core.win_integration import unregister_context_menu_and_openwith

        unregister_context_menu_and_openwith()
        return 0

    initial = _extract_initial_path(sys.argv)
    open_assoc_on_start = "--associate" in sys.argv

    from PySide6.QtCore import QThreadPool, Qt, QTimer
    from PySide6.QtGui import QFont, QGuiApplication, QImageReader
    from PySide6.QtWidgets import QApplication

    QImageReader.setAllocationLimit(1024)

    QGuiApplication.setHighDpiScaleFactorRoundingPolicy(
        Qt.HighDpiScaleFactorRoundingPolicy.PassThrough
    )

    app = QApplication(sys.argv)

    # Fast handoff ONLY if a running instance pipe actually exists
    if initial and _has_running_instance():
        from PySide6.QtNetwork import QLocalSocket

        sock = QLocalSocket()
        sock.connectToServer(SINGLE_INSTANCE_KEY)
        if sock.waitForConnected(45):
            sock.write(initial.encode("utf-8"))
            sock.flush()
            sock.waitForBytesWritten(100)
            sock.disconnectFromServer()
            return 0

    from picview import __app_name__, __version__
    from picview.core.config import ConfigManager, OpeningMode
    from picview.core.win_integration import (
        apply_windows_dwm_style,
        is_registered_to_current_exe,
        register_file_associations,
    )
    from picview.ui.main_window import PicViewMainWindow
    from picview.ui.theme import DARK_GLASS_QSS, get_app_icon

    app.setApplicationName(__app_name__)
    app.setApplicationVersion(__version__)
    app.setFont(QFont("Microsoft YaHei UI", 9))
    app.setWindowIcon(get_app_icon(64))
    app.setStyleSheet(DARK_GLASS_QSS)
    app.setQuitOnLastWindowClosed(True)

    config_mgr = ConfigManager()
    windows: list[PicViewMainWindow] = []

    def _norm_folder(path: str | None) -> str:
        if not path:
            return ""
        try:
            abs_p = os.path.abspath(path)
            target = abs_p if os.path.isdir(abs_p) else os.path.dirname(abs_p)
            return os.path.normcase(os.path.normpath(target))
        except Exception:
            return ""

    def _focus_window(win: PicViewMainWindow) -> None:
        if win.isMinimized():
            win.showNormal()
        win.show()
        win.raise_()
        win.activateWindow()
        if sys.platform == "win32":
            try:
                ctypes.windll.user32.SetForegroundWindow(int(win.winId()))
            except Exception:
                pass

    def create_window(path: str | None = None) -> PicViewMainWindow:
        anchor = next((w for w in windows if w.isActiveWindow()), windows[-1] if windows else None)
        win = PicViewMainWindow(config_mgr, initial_path=path)
        win.setAttribute(Qt.WidgetAttribute.WA_DeleteOnClose, True)
        win.set_open_router(route_open_path)
        win.spawn_new_window.connect(lambda p: create_window(p or None))
        win.window_closed.connect(lambda w: windows.remove(w) if w in windows else None)
        if anchor is not None and not anchor.isFullScreen() and not anchor.isMaximized():
            screen = anchor.screen() or QGuiApplication.primaryScreen()
            avail = screen.availableGeometry() if screen else None
            nx = anchor.x() + 28
            ny = anchor.y() + 28
            if avail is not None:
                if nx + win.width() > avail.right():
                    nx = avail.left() + 40
                if ny + win.height() > avail.bottom():
                    ny = avail.top() + 32
            win.move(nx, ny)
        windows.append(win)
        apply_windows_dwm_style(
            int(win.winId()),
            rounded=not win._is_fullscreen,
            backdrop="acrylic" if (config_mgr.data.enable_frosted_glass and not win._is_fullscreen) else "none",
        )
        win.show()
        return win

    def route_open_path(
        path: str,
        source_win: PicViewMainWindow | None = None,
        force_new: bool = False,
    ) -> PicViewMainWindow:
        if force_new or not windows:
            win = create_window(path)
            _focus_window(win)
            return win

        mode = config_mgr.data.opening_mode
        active = source_win or next((w for w in windows if w.isActiveWindow()), windows[-1])

        if mode == OpeningMode.MULTI_WINDOW:
            if not active.canvas.has_image() and not active._current_folder:
                active.open_path(path, _routed=True)
                _focus_window(active)
                return active
            win = create_window(path)
            _focus_window(win)
            return win

        if mode == OpeningMode.SINGLE_WINDOW:
            active.open_path(path, _routed=True)
            _focus_window(active)
            return active

        # Default: OpeningMode.DIFFERENT_FOLDER
        target_dir = _norm_folder(path)
        if target_dir and _norm_folder(active._current_folder) == target_dir:
            active.open_path(path, _routed=True)
            _focus_window(active)
            return active

        if target_dir:
            for existing in windows:
                if _norm_folder(existing._current_folder) == target_dir:
                    existing.open_path(path, _routed=True)
                    _focus_window(existing)
                    return existing

        if not active.canvas.has_image() and not active._current_folder:
            active.open_path(path, _routed=True)
            _focus_window(active)
            return active

        win = create_window(path)
        _focus_window(win)
        return win

    primary = create_window(initial)

    # Auto-register current WhiteSee.exe path into Windows 'Open With' & right-click menu on first run or upgrade!
    def _auto_register_if_needed() -> None:
        if config_mgr.data.auto_register_openwith and not is_registered_to_current_exe():
            from picview.core.folder_scanner import VIDEO_EXTENSIONS

            saved = config_mgr.data.associated_extensions
            exts = sorted(set(saved) | VIDEO_EXTENSIONS) if saved else None
            register_file_associations(
                extensions=exts,
                set_default_progid=True,
                open_windows_default_ui=False,
            )
            if exts is not None:
                config_mgr.data.associated_extensions = exts
                config_mgr.save()

    QTimer.singleShot(180, _auto_register_if_needed)

    if open_assoc_on_start:
        QTimer.singleShot(120, primary.open_association_dialog)

    # Start IPC listener AFTER first frame is already painted on screen!
    def _start_ipc_server() -> None:
        from PySide6.QtNetwork import QLocalServer

        server = QLocalServer(app)
        QLocalServer.removeServer(SINGLE_INSTANCE_KEY)
        server.listen(SINGLE_INSTANCE_KEY)

        def _on_new_ipc_connection() -> None:
            conn = server.nextPendingConnection()
            if not conn:
                return
            if conn.waitForReadyRead(200):
                raw = bytes(conn.readAll()).decode("utf-8", errors="ignore").strip()
                if raw and os.path.exists(raw):
                    route_open_path(raw)
            conn.close()
            conn.deleteLater()

        server.newConnection.connect(_on_new_ipc_connection)

    QTimer.singleShot(50, _start_ipc_server)

    exit_code = app.exec()
    pool = QThreadPool.globalInstance()
    pool.clear()
    pool.waitForDone(1500)
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
