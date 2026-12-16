"""WhiteSee for Windows — Ultra-fast cold startup & single-instance Explorer handoff."""

from __future__ import annotations

import ctypes
import os
import sys

SINGLE_INSTANCE_KEY = "WhiteSee_SingleInstance_IPC_v1"
PIPE_PATH = rf"\\.\pipe\{SINGLE_INSTANCE_KEY}"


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
    if sys.platform == "win32":
        try:
            ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID("WhiteSee.ImageViewer.1")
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

    from PySide6.QtCore import Qt, QTimer
    from PySide6.QtGui import QFont, QGuiApplication
    from PySide6.QtWidgets import QApplication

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
    from picview.core.config import ConfigManager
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

    def create_window(path: str | None = None) -> PicViewMainWindow:
        win = PicViewMainWindow(config_mgr, initial_path=path)
        win.spawn_new_window.connect(lambda p: create_window(p or None))
        win.destroyed.connect(lambda: windows.remove(win) if win in windows else None)
        windows.append(win)
        apply_windows_dwm_style(int(win.winId()), rounded=not win._is_fullscreen)
        win.show()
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
                    target = windows[-1] if windows else create_window(None)
                    target.open_path(raw)
                    if target.isMinimized():
                        target.showNormal()
                    target.show()
                    target.raise_()
                    target.activateWindow()
                    if sys.platform == "win32":
                        try:
                            ctypes.windll.user32.SetForegroundWindow(int(target.winId()))
                        except Exception:
                            pass
            conn.close()

        server.newConnection.connect(_on_new_ipc_connection)

    QTimer.singleShot(50, _start_ipc_server)

    return app.exec()


if __name__ == "__main__":
    raise SystemExit(main())
