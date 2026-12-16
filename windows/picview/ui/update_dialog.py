"""Update available / download progress dialog for WhiteSee."""

from __future__ import annotations

import os
from pathlib import Path

from PySide6.QtCore import QThread, Qt, Signal
from PySide6.QtGui import QDesktopServices
from PySide6.QtCore import QUrl
from PySide6.QtWidgets import (
    QApplication,
    QDialog,
    QHBoxLayout,
    QLabel,
    QPlainTextEdit,
    QProgressBar,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from ..core.updater import (
    UpdateInfo,
    check_for_updates,
    download_file,
    launch_update_install,
    preferred_download_url,
)
from ..core.win_integration import apply_windows_dwm_style
from .theme import get_app_icon


class UpdateCheckThread(QThread):
    result_ready = Signal(object, str)  # UpdateInfo | None, error_msg

    def __init__(self, current_version: str, parent=None) -> None:
        super().__init__(parent)
        self._ver = current_version

    def run(self) -> None:
        try:
            info = check_for_updates(self._ver)
            self.result_ready.emit(info, "")
        except Exception as exc:
            self.result_ready.emit(None, str(exc))


class _DownloadThread(QThread):
    progress = Signal(int, int)
    finished_ok = Signal(str)
    failed = Signal(str)

    def __init__(self, url: str, dest: Path, parent=None) -> None:
        super().__init__(parent)
        self._url = url
        self._dest = dest
        self._cancelled = False

    def cancel(self) -> None:
        self._cancelled = True

    def run(self) -> None:
        try:
            out = download_file(
                self._url,
                self._dest,
                progress_cb=lambda d, t: self.progress.emit(d, t),
                cancel_check=lambda: self._cancelled,
            )
            self.finished_ok.emit(str(out))
        except Exception as exc:
            self.failed.emit(str(exc))


class UpdateDialog(QDialog):
    """Dark glass dialog displaying release notes & downloading/installing updates."""

    ignore_version_requested = Signal(str)

    def __init__(self, current_version: str, info: UpdateInfo, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._info = info
        self._dl_thread: _DownloadThread | None = None
        dl_url, self._is_setup = preferred_download_url(info)
        self._dl_url = dl_url

        self.setWindowTitle("发现 WhiteSee 新版本")
        self.setWindowIcon(get_app_icon(64))
        self.setFixedSize(480, 390)
        self.setStyleSheet(
            """
            QDialog { background-color: #16181F; color: #EAECEF; }
            QPlainTextEdit {
                background: rgba(255, 255, 255, 10);
                border: 1px solid rgba(255, 255, 255, 18);
                border-radius: 10px;
                padding: 8px;
                color: #CBD5E1;
                font-size: 12px;
            }
            QProgressBar {
                background: rgba(255, 255, 255, 14);
                border: none; border-radius: 6px;
                height: 16px; text-align: center; color: #F8FAFC; font-size: 11px;
            }
            QProgressBar::chunk { background: #0A84FF; border-radius: 6px; }
            """
        )

        root = QVBoxLayout(self)
        root.setContentsMargins(18, 16, 18, 16)
        root.setSpacing(10)

        hdr = QLabel(f"发现新版本 {info.tag}（当前 v{current_version}）")
        hdr.setStyleSheet("font-size: 16px; font-weight: 600; color: #F8FAFC;")
        root.addWidget(hdr)

        pkg_type = "安装程序 (Setup.exe)" if self._is_setup else "绿色便携版 (Portable.zip · 自动替换并重启)"
        sub = QLabel(f"更新包类型：{pkg_type}")
        sub.setStyleSheet("font-size: 12px; color: #93C5FD;")
        root.addWidget(sub)

        self.txt_notes = QPlainTextEdit()
        self.txt_notes.setReadOnly(True)
        self.txt_notes.setPlainText(info.notes or f"WhiteSee {info.tag} 更新已发布。")
        root.addWidget(self.txt_notes, 1)

        self.progress = QProgressBar()
        self.progress.setRange(0, 100)
        self.progress.setValue(0)
        self.progress.hide()
        root.addWidget(self.progress)

        self.lbl_status = QLabel("")
        self.lbl_status.setWordWrap(True)
        self.lbl_status.setStyleSheet("font-size: 12px; color: #93C5FD;")
        self.lbl_status.hide()
        root.addWidget(self.lbl_status)

        foot = QHBoxLayout()
        btn_ignore = QPushButton("忽略此版本")
        btn_ignore.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_ignore.setStyleSheet(self._sec_qss())
        btn_ignore.clicked.connect(self._on_ignore)

        btn_web = QPushButton("浏览器打开")
        btn_web.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_web.setStyleSheet(self._sec_qss())
        btn_web.clicked.connect(lambda: QDesktopServices.openUrl(QUrl(self._info.html_url)))

        btn_later = QPushButton("稍后再说")
        btn_later.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_later.setStyleSheet(self._sec_qss())
        btn_later.clicked.connect(self._on_cancel)

        self.btn_update = QPushButton("立即下载并更新")
        self.btn_update.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_update.setStyleSheet(
            "QPushButton { background: #0A84FF; border: none; border-radius: 8px; padding: 7px 14px; color: #FFF; font-size: 12px; font-weight: 600; }"
            "QPushButton:hover { background: #1E90FF; }"
        )
        self.btn_update.clicked.connect(self._start_download)

        foot.addWidget(btn_ignore)
        foot.addWidget(btn_web)
        foot.addStretch(1)
        foot.addWidget(btn_later)
        foot.addWidget(self.btn_update)
        root.addLayout(foot)

    @staticmethod
    def _sec_qss() -> str:
        return (
            "QPushButton { background: rgba(255,255,255,14); border: 1px solid rgba(255,255,255,22); "
            "border-radius: 8px; padding: 7px 10px; color: #E2E8F0; font-size: 12px; }"
            "QPushButton:hover { background: rgba(255,255,255,26); }"
        )

    def showEvent(self, event) -> None:
        super().showEvent(event)
        apply_windows_dwm_style(int(self.winId()), rounded=True)

    def _on_ignore(self) -> None:
        self.ignore_version_requested.emit(self._info.version)
        self.reject()

    def _on_cancel(self) -> None:
        if self._dl_thread and self._dl_thread.isRunning():
            self._dl_thread.cancel()
            self._dl_thread.wait(800)
        self.reject()

    def _start_download(self) -> None:
        self.btn_update.setEnabled(False)
        self.progress.show()
        self.progress.setValue(0)
        self.lbl_status.show()
        self.lbl_status.setText("正在连接 GitHub 下载更新包…")
        dl_dir = Path.home() / "Downloads"
        if not dl_dir.exists():
            dl_dir = Path(os.environ.get("TEMP", "."))
        dest = dl_dir / self._dl_url.rsplit("/", 1)[-1]
        self._dl_thread = _DownloadThread(self._dl_url, dest, self)
        self._dl_thread.progress.connect(self._on_progress)
        self._dl_thread.finished_ok.connect(self._on_downloaded)
        self._dl_thread.failed.connect(self._on_failed)
        self._dl_thread.start()

    def _on_progress(self, done: int, total: int) -> None:
        if total > 0:
            pct = int(done * 100 / total)
            self.progress.setValue(pct)
            self.lbl_status.setText(f"正在下载… {done / (1024*1024):.1f} / {total / (1024*1024):.1f} MB ({pct}%)")
        else:
            self.progress.setRange(0, 0)
            self.lbl_status.setText(f"正在下载… {done / (1024*1024):.1f} MB")

    def _on_downloaded(self, path_str: str) -> None:
        self.progress.setRange(0, 100)
        self.progress.setValue(100)
        try:
            should_quit, msg = launch_update_install(Path(path_str), self._is_setup)
            self.lbl_status.setText(msg)
            if should_quit:
                QApplication.quit()
            else:
                self.accept()
        except Exception as exc:
            self.lbl_status.setText(f"启动更新失败：{exc}")
            self.btn_update.setEnabled(True)

    def _on_failed(self, err: str) -> None:
        self.progress.hide()
        self.lbl_status.setText(f"下载失败：{err}（可点击「浏览器打开」手动下载）")
        self.btn_update.setEnabled(True)
