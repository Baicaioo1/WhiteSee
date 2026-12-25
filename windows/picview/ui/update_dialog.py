"""Update available / download progress dialog for WhiteSee."""

from __future__ import annotations

import os
from pathlib import Path

from PySide6.QtCore import QThread, QUrl, Qt, Signal
from PySide6.QtGui import QColor, QDesktopServices, QFont, QPainter
from PySide6.QtWidgets import (
    QApplication,
    QCheckBox,
    QDialog,
    QFrame,
    QHBoxLayout,
    QLabel,
    QPlainTextEdit,
    QProgressBar,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from ..core.config import AppConfig
from ..core.thread_utils import retire_qthread
from ..core.updater import (
    CURRENT_RELEASE_NOTES,
    GITHUB_REPO,
    UpdateInfo,
    cleanup_obsolete_cache,
    fetch_latest_release,
    find_cached_package,
    launch_update_install,
    obtain_update_package,
    preferred_download_asset,
    prepare_portable_extract,
)
from ..core.win_integration import apply_windows_dwm_style
from .theme import SmoothButton, get_app_icon

LATEST_WEB_URL = f"https://github.com/{GITHUB_REPO}/releases/latest"


class UpdateCheckThread(QThread):
    result_ready = Signal(object, str)  # UpdateInfo | None, error_msg

    def __init__(self, current_version: str, parent=None) -> None:
        super().__init__(parent)
        self._ver = current_version
        self._cancelled = False

    def cancel(self) -> None:
        self._cancelled = True

    def run(self) -> None:
        try:
            info = fetch_latest_release(self._ver)
            if not self._cancelled:
                self.result_ready.emit(info, "")
        except Exception as exc:
            if not self._cancelled:
                self.result_ready.emit(None, str(exc))


class _DownloadThread(QThread):
    progress = Signal(int, int, float, str)
    status_changed = Signal(str)
    finished_ok = Signal(str, str, bool)
    failed = Signal(str)

    def __init__(self, info: UpdateInfo, is_setup: bool, parent=None) -> None:
        super().__init__(parent)
        self._info = info
        self._is_setup = is_setup
        self._cancelled = False

    def cancel(self) -> None:
        self._cancelled = True

    def run(self) -> None:
        try:
            out, is_setup, from_cache = obtain_update_package(
                self._info,
                progress_cb=lambda d, t, spd, route: self.progress.emit(d, t, spd, route),
                status_cb=lambda msg: self.status_changed.emit(msg),
                cancel_check=lambda: self._cancelled,
            )
            prepared = ""
            if not is_setup:
                self.status_changed.emit("安装包就绪，正在解压校验更新文件…")
                prepared = str(prepare_portable_extract(out))
            self.finished_ok.emit(str(out), prepared, from_cache)
        except Exception as exc:
            self.failed.emit(str(exc))


class UpdateDialog(QDialog):
    """Dark glass update dialog displaying release notes, download controls, and auto/mute update toggles."""

    ignore_version_requested = Signal(str)
    preferences_changed = Signal(bool, bool)

    def __init__(
        self,
        current_version: str,
        cfg: AppConfig,
        info: UpdateInfo | None = None,
        mode: str = "available",
        parent: QWidget | None = None,
    ) -> None:
        super().__init__(parent)
        self._current_version = current_version
        self._cfg = cfg
        self._info = info
        self._mode = mode
        self._error_msg = ""
        self._closing = False
        self._check_thread: UpdateCheckThread | None = None
        self._dl_thread: _DownloadThread | None = None
        self._dl_url = ""
        self._is_setup = True
        self._cached_pkg: Path | None = None

        self.setWindowIcon(get_app_icon(64))
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setFixedSize(504, 478)
        self.setStyleSheet(
            """
            QDialog { background: transparent; color: #EAECEF; }
            QPlainTextEdit {
                background: rgba(255, 255, 255, 10);
                border: 1px solid rgba(255, 255, 255, 18);
                border-radius: 10px;
                padding: 10px;
                color: #CBD5E1;
                font-size: 12px;
            }
            QCheckBox { color: #CBD5E1; font-size: 12px; spacing: 7px; }
            QCheckBox::indicator {
                width: 15px; height: 15px; border-radius: 4px;
                border: 1px solid rgba(255, 255, 255, 55); background: rgba(255, 255, 255, 10);
            }
            QCheckBox::indicator:checked { background: #0A84FF; border-color: #0A84FF; }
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

        # Header
        hdr_row = QHBoxLayout()
        hdr_row.setSpacing(12)
        icon_lbl = QLabel()
        icon_lbl.setPixmap(get_app_icon(40).pixmap(40, 40))
        hdr_row.addWidget(icon_lbl)

        title_col = QVBoxLayout()
        title_col.setSpacing(2)
        self.lbl_hdr = QLabel()
        self.lbl_hdr.setStyleSheet("font-size: 16px; font-weight: 600; color: #F8FAFC;")
        self.lbl_banner = QLabel()
        self.lbl_banner.setWordWrap(True)
        self.lbl_banner.setStyleSheet("font-size: 12px; color: #93C5FD;")
        title_col.addWidget(self.lbl_hdr)
        title_col.addWidget(self.lbl_banner)
        hdr_row.addLayout(title_col, 1)
        root.addLayout(hdr_row)

        lbl_notes_hdr = QLabel("本次更新内容")
        lbl_notes_hdr.setStyleSheet("font-size: 12px; font-weight: 600; color: #E2E8F0;")
        root.addWidget(lbl_notes_hdr)

        self.txt_notes = QPlainTextEdit()
        self.txt_notes.setReadOnly(True)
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

        # Update prompt preferences card (always accessible in dialog)
        pref_card = QFrame()
        pref_card.setStyleSheet(
            "QFrame { background: rgba(255, 255, 255, 9); border: 1px solid rgba(255, 255, 255, 18); border-radius: 9px; }"
        )
        pref_lay = QVBoxLayout(pref_card)
        pref_lay.setContentsMargins(12, 8, 12, 8)
        pref_lay.setSpacing(5)

        toggles_row = QHBoxLayout()
        toggles_row.setSpacing(18)
        self.chk_auto_check = QCheckBox("自动检查更新")
        self.chk_auto_check.setChecked(cfg.auto_check_updates)
        self.chk_auto_check.setToolTip("启动 WhiteSee 时在后台自动检测 GitHub Releases 新版本")
        self.chk_auto_check.toggled.connect(self._on_pref_toggled)

        self.chk_mute_prompts = QCheckBox("不提示更新")
        self.chk_mute_prompts.setChecked(cfg.mute_update_prompts)
        self.chk_mute_prompts.setToolTip("开启后不再自动弹出更新提醒弹窗，仍可随时手动检查更新")
        self.chk_mute_prompts.toggled.connect(self._on_pref_toggled)

        toggles_row.addWidget(self.chk_auto_check)
        toggles_row.addWidget(self.chk_mute_prompts)
        toggles_row.addStretch(1)
        pref_lay.addLayout(toggles_row)

        self.lbl_pref_hint = QLabel()
        self.lbl_pref_hint.setStyleSheet("font-size: 11px; color: #94A3B8; border: none; background: transparent;")
        pref_lay.addWidget(self.lbl_pref_hint)
        root.addWidget(pref_card)
        self._refresh_pref_hint()

        # Footer action buttons
        foot = QHBoxLayout()
        foot.setSpacing(8)
        def _sec_btn(label: str, cb) -> SmoothButton:
            b = SmoothButton(
                label,
                radius=8.0,
                bg=QColor(255, 255, 255, 15),
                hover_bg=QColor(255, 255, 255, 28),
                pressed_bg=QColor(255, 255, 255, 40),
                border=QColor(255, 255, 255, 24),
                text_color=QColor("#E2E8F0"),
                hover_text_color=QColor("#FFFFFF"),
                font_size=12,
                font_weight=QFont.Weight.Normal,
                pad_x=11,
                pad_y=6,
            )
            b.clicked.connect(cb)
            return b

        self.btn_ignore = _sec_btn("忽略此版本", self._on_ignore)
        self.btn_recheck = _sec_btn("重新检查", self._start_check)
        self.btn_web = _sec_btn("打开发布页", self._open_release_page)
        self.btn_close = _sec_btn("关闭", self._on_cancel)

        self.btn_update = SmoothButton(
            "立即更新并重启",
            radius=8.0,
            bg=QColor("#0A84FF"),
            hover_bg=QColor("#1E90FF"),
            pressed_bg=QColor("#0070E0"),
            text_color=QColor("#FFFFFF"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=12,
            font_weight=QFont.Weight.DemiBold,
            pad_x=14,
            pad_y=6,
        )
        self.btn_update.clicked.connect(self._start_download)

        foot.addWidget(self.btn_ignore)
        foot.addWidget(self.btn_recheck)
        foot.addWidget(self.btn_web)
        foot.addStretch(1)
        foot.addWidget(self.btn_close)
        foot.addWidget(self.btn_update)
        root.addLayout(foot)

        self._apply_mode(mode)
        if mode == "checking":
            self._start_check()

    @staticmethod
    def _sec_qss() -> str:
        return (
            "QPushButton { background: rgba(255,255,255,14); border: 1px solid rgba(255,255,255,22); "
            "border-radius: 8px; padding: 7px 10px; color: #E2E8F0; font-size: 12px; }"
            "QPushButton:hover { background: rgba(255,255,255,26); }"
        )

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setCompositionMode(QPainter.CompositionMode.CompositionMode_Source)
        p.fillRect(self.rect(), QColor(10, 11, 15, 208 if self._cfg.enable_frosted_glass else 255))

    def showEvent(self, event) -> None:
        super().showEvent(event)
        apply_windows_dwm_style(
            int(self.winId()),
            rounded=True,
            backdrop="acrylic" if self._cfg.enable_frosted_glass else "none",
        )
        if self._mode == "whats_new":
            self.raise_()
            self.activateWindow()

    def _refresh_pref_hint(self) -> None:
        if self.chk_mute_prompts.isChecked():
            self.lbl_pref_hint.setText("已开启「不提示更新」：不会自动弹窗打扰，可在设置或菜单中随时手动检查。")
        elif self.chk_auto_check.isChecked():
            self.lbl_pref_hint.setText("启动时自动检查更新；发现新版本或完成升级时展示本次更新内容。")
        else:
            self.lbl_pref_hint.setText("已关闭启动自动检查；可在设置或右键菜单中手动检查更新。")

    def _on_pref_toggled(self) -> None:
        auto = self.chk_auto_check.isChecked()
        mute = self.chk_mute_prompts.isChecked()
        self._cfg.auto_check_updates = auto
        self._cfg.mute_update_prompts = mute
        self._refresh_pref_hint()
        self.preferences_changed.emit(auto, mute)

    def _apply_mode(self, mode: str) -> None:
        self._mode = mode
        if mode == "checking":
            self.setWindowTitle("WhiteSee 软件更新")
            self.lbl_hdr.setText(f"WhiteSee 软件更新（当前 v{self._current_version}）")
            self.lbl_banner.setStyleSheet("font-size: 12px; color: #93C5FD;")
            self.lbl_banner.setText("正在连接 GitHub 检查最新版本…")
            self.txt_notes.setPlainText(CURRENT_RELEASE_NOTES)
            self.btn_ignore.hide()
            self.btn_recheck.hide()
            self.btn_web.hide()
            self.btn_update.hide()
            self.btn_close.setText("取消")
        elif mode == "available" and self._info is not None:
            dl_url, is_setup, exp_size, exp_sha = preferred_download_asset(self._info)
            self._dl_url = dl_url
            self._is_setup = is_setup
            asset_name = dl_url.rsplit("/", 1)[-1]
            try:
                cleanup_obsolete_cache(keep_version=self._info.version)
                self._cached_pkg = find_cached_package(
                    self._info.version,
                    asset_name,
                    is_setup,
                    expected_size=exp_size,
                    expected_sha256=exp_sha,
                )
            except Exception:
                self._cached_pkg = None
            pkg_type = "应用内静默安装并自动重启 (Setup)" if is_setup else "应用内自动替换更新并重启 (绿色版)"
            self.setWindowTitle("发现 WhiteSee 新版本")
            self.lbl_hdr.setText(f"发现新版本 {self._info.tag}（当前 v{self._current_version}）")
            if self._cached_pkg is not None:
                cached_mb = self._cached_pkg.stat().st_size / (1024 * 1024)
                self.lbl_banner.setStyleSheet("font-size: 12px; color: #4ADE80;")
                self.lbl_banner.setText(f"已缓存 {self._info.tag} 安装包（{cached_mb:.1f} MB），无需重新下载 · {pkg_type}")
                self.btn_update.setText("直接安装已缓存更新并重启")
            else:
                size_hint = f"（约 {exp_size / (1024 * 1024):.1f} MB）" if exp_size > 0 else ""
                self.lbl_banner.setStyleSheet("font-size: 12px; color: #93C5FD;")
                self.lbl_banner.setText(f"更新方式：{pkg_type}{size_hint}")
                self.btn_update.setText("立即更新并重启")
            self.txt_notes.setPlainText(self._info.notes or f"WhiteSee {self._info.tag} 更新已发布。")
            self.btn_ignore.show()
            self.btn_recheck.hide()
            self.btn_web.show()
            self.btn_update.show()
            self.btn_update.setEnabled(True)
            self.btn_close.setText("稍后再说")
        elif mode in ("up_to_date", "whats_new"):
            try:
                cleanup_obsolete_cache(current_version=self._current_version)
            except Exception:
                pass
            is_whats_new = mode == "whats_new"
            self.setWindowTitle("WhiteSee 本次更新内容" if is_whats_new else "WhiteSee 软件更新")
            self.lbl_hdr.setText(
                f"WhiteSee 已更新至 v{self._current_version}"
                if is_whats_new
                else f"当前已是最新版本（v{self._current_version}）"
            )
            self.lbl_banner.setStyleSheet("font-size: 12px; color: #4ADE80;")
            self.lbl_banner.setText(
                f"已为你展示 v{self._current_version} 的更新内容"
                if is_whats_new
                else f"未检测到更高版本，下方为当前 v{self._current_version} 更新内容"
            )
            notes = CURRENT_RELEASE_NOTES
            if self._info is not None and self._info.version == self._current_version and self._info.notes:
                notes = self._info.notes
            self.txt_notes.setPlainText(notes)
            self.btn_ignore.hide()
            self.btn_recheck.show()
            self.btn_recheck.setText("重新检查")
            self.btn_web.show()
            self.btn_update.hide()
            self.btn_close.setText("关闭")
        else:
            self.setWindowTitle("WhiteSee 软件更新")
            self.lbl_hdr.setText(f"检查更新失败（当前 v{self._current_version}）")
            self.lbl_banner.setStyleSheet("font-size: 12px; color: #FBBF24;")
            self.lbl_banner.setText(self._error_msg or "无法连接到 GitHub，请检查网络后重试。")
            self.txt_notes.setPlainText(CURRENT_RELEASE_NOTES)
            self.btn_ignore.hide()
            self.btn_recheck.show()
            self.btn_recheck.setText("重试")
            self.btn_web.show()
            self.btn_update.hide()
            self.btn_close.setText("关闭")

    def _start_check(self) -> None:
        if self._check_thread and self._check_thread.isRunning():
            return
        self._error_msg = ""
        self._apply_mode("checking")
        self._check_thread = UpdateCheckThread(self._current_version, self)
        self._check_thread.result_ready.connect(self._on_check_finished)
        self._check_thread.start()

    def _on_check_finished(self, info: UpdateInfo | None, err: str) -> None:
        if self._closing:
            return
        if err:
            self._error_msg = err
            self._apply_mode("error")
            return
        self._info = info
        if info is not None and info.is_newer:
            self._apply_mode("available")
        else:
            self._apply_mode("up_to_date")

    def _open_release_page(self) -> None:
        url = self._info.html_url if (self._info and self._info.html_url) else LATEST_WEB_URL
        QDesktopServices.openUrl(QUrl(url))

    def _on_ignore(self) -> None:
        if self._info is not None:
            self.ignore_version_requested.emit(self._info.version)
        self.reject()

    def _cleanup_threads(self) -> None:
        self._closing = True
        retire_qthread(self._dl_thread, wait_ms=400)
        self._dl_thread = None
        retire_qthread(self._check_thread, wait_ms=250)
        self._check_thread = None

    def _on_cancel(self) -> None:
        self._cleanup_threads()
        self.reject()

    def reject(self) -> None:
        self._cleanup_threads()
        super().reject()

    def closeEvent(self, event) -> None:
        self._cleanup_threads()
        super().closeEvent(event)

    def _start_download(self) -> None:
        if self._info is None or not self._dl_url:
            return
        self.btn_update.setEnabled(False)
        self.progress.show()
        self.progress.setRange(0, 100)
        self.progress.setValue(0)
        self.lbl_status.show()
        self.lbl_status.setText(
            "正在校验并复用本地缓存安装包…" if self._cached_pkg is not None else "正在优选最快的 GitHub 下载通道…"
        )
        self._dl_thread = _DownloadThread(self._info, self._is_setup, self)
        self._dl_thread.progress.connect(self._on_progress)
        self._dl_thread.status_changed.connect(self._on_dl_status)
        self._dl_thread.finished_ok.connect(self._on_downloaded)
        self._dl_thread.failed.connect(self._on_failed)
        self._dl_thread.start()

    def _on_dl_status(self, text: str) -> None:
        if "解压" in text or "优选" in text:
            self.progress.setRange(0, 0)
        self.lbl_status.setText(text)

    def _on_progress(self, done: int, total: int, speed_bps: float, route: str) -> None:
        spd_txt = f" · {speed_bps / (1024 * 1024):.2f} MB/s" if speed_bps > 1024 else ""
        route_txt = f"（{route}）" if route else ""
        if total > 0:
            self.progress.setRange(0, 100)
            pct = min(100, int(done * 100 / total))
            self.progress.setValue(pct)
            self.lbl_status.setText(
                f"正在下载更新{route_txt}… {done / (1024 * 1024):.1f} / {total / (1024 * 1024):.1f} MB ({pct}%){spd_txt}"
            )
        else:
            self.progress.setRange(0, 0)
            self.lbl_status.setText(f"正在下载更新{route_txt}… {done / (1024 * 1024):.1f} MB{spd_txt}")

    def _on_downloaded(self, path_str: str, prepared_str: str, from_cache: bool) -> None:
        self.progress.setRange(0, 100)
        self.progress.setValue(100)
        try:
            prepared_dir = Path(prepared_str) if prepared_str else None
            target_ver = self._info.version if self._info is not None else ""
            should_quit, msg = launch_update_install(
                Path(path_str),
                self._is_setup,
                prepared_dir=prepared_dir,
                target_version=target_ver,
            )
            prefix = "已复用本地缓存，" if from_cache else ""
            self.lbl_status.setText(prefix + msg)
            if should_quit:
                app = QApplication.instance()
                if app is not None:
                    for w in list(app.topLevelWidgets()):
                        if w is not self and w.isVisible():
                            w.close()
                self.accept()
                if app is not None:
                    app.quit()
            else:
                self.accept()
        except Exception as exc:
            self.lbl_status.setText(f"自动更新失败：{exc}")
            self.btn_update.setEnabled(True)

    def _on_failed(self, err: str) -> None:
        self.progress.hide()
        self.lbl_status.setText(f"下载失败：{err}（可点击「打开发布页」手动下载）")
        self.btn_update.setEnabled(True)
