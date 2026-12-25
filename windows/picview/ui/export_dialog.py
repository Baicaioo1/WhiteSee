"""Media Export & Format Conversion dialogs for Images, Videos, Live Photos, and Batch Processing."""

from __future__ import annotations

import os
from pathlib import Path

from PySide6.QtCore import QThread, Qt, Signal
from PySide6.QtGui import QImage
from PySide6.QtWidgets import (
    QApplication,
    QCheckBox,
    QComboBox,
    QDialog,
    QDoubleSpinBox,
    QFileDialog,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QProgressBar,
    QPushButton,
    QSlider,
    QSpinBox,
    QVBoxLayout,
    QWidget,
)

from ..core.crop_engine import save_exported_qimage, unique_output_path
from ..core.folder_scanner import is_video_file
from ..core.image_loader import load_image_sync
from ..core.media_engine import convert_media
from ..core.win_integration import apply_windows_dwm_style, reveal_in_explorer
from .theme import get_app_icon

EXPORT_FORMATS = [
    ("PNG（无损 · 保留透明通道）", "png"),
    ("JPEG（高压缩照片）", "jpg"),
    ("WebP（现代高画质 · 支持透明）", "webp"),
    ("TIFF（印刷无损）", "tiff"),
    ("BMP（位图）", "bmp"),
    ("PDF（单页矢量容器）", "pdf"),
]

_TARGET_EXT_MAP = {
    "png": "png",
    "jpg": "jpg",
    "webp": "webp",
    "tiff": "tiff",
    "bmp": "bmp",
    "pdf": "pdf",
    "gif": "gif",
    "webp_anim": "webp",
    "mp4": "mp4",
    "mov": "mov",
}


class _ConvertWorker(QThread):
    progress = Signal(int)
    done = Signal(bool, str)

    def __init__(self, kwargs: dict) -> None:
        super().__init__()
        self._kwargs = kwargs
        self._cancelled = False

    def cancel(self) -> None:
        self._cancelled = True

    def run(self) -> None:
        ok, msg = convert_media(progress_cb=lambda v: None if self._cancelled else self.progress.emit(v), **self._kwargs)
        if not self._cancelled:
            self.done.emit(ok, msg)


class _BatchConvertWorker(QThread):
    progress = Signal(int, int, str)  # current, total, filename
    done = Signal(int, int, str)      # ok_count, total, last_saved

    def __init__(self, paths: list[str], out_dir: str, ext: str, quality: int, max_edge: int) -> None:
        super().__init__()
        self._paths = list(paths)
        self._out_dir = out_dir
        self._ext = ext
        self._quality = quality
        self._max_edge = max_edge
        self._cancelled = False

    def cancel(self) -> None:
        self._cancelled = True

    def run(self) -> None:
        ok_cnt = 0
        last_saved = ""
        total = len(self._paths)
        for i, src in enumerate(self._paths):
            if self._cancelled or self.isInterruptionRequested():
                break
            self.progress.emit(i, total, os.path.basename(src))
            dest = unique_output_path(self._out_dir, Path(src).stem, self._ext)
            if self._ext == "mp4" or is_video_file(src):
                ok, saved = convert_media(src, dest, self._ext, quality=self._quality, max_edge=self._max_edge)
            else:
                loaded = load_image_sync(src)
                if not loaded.error and not loaded.qimage.isNull():
                    ok, saved = save_exported_qimage(loaded.qimage, dest, self._ext, quality=self._quality, max_edge=self._max_edge)
                else:
                    ok, saved = False, ""
            if ok:
                ok_cnt += 1
                last_saved = saved
            self.progress.emit(i + 1, total, os.path.basename(src))
        if not self._cancelled:
            self.done.emit(ok_cnt, total, last_saved)


class MediaConvertDialog(QDialog):
    """Unified converter dialog for Images, Videos, and Live Photos."""

    def __init__(
        self,
        src_path: str | None,
        current_frame: QImage | None,
        live_video_path: str | None = None,
        default_dir: str = "",
        parent: QWidget | None = None,
    ) -> None:
        super().__init__(parent)
        self._src_path = src_path
        self._frame = current_frame
        self._live_video = live_video_path
        self._is_video = bool(src_path and is_video_file(src_path))
        self._is_live = bool(not self._is_video and live_video_path)
        self._worker: _ConvertWorker | None = None

        kind_title = "视频格式转换" if self._is_video else ("实况照片转换" if self._is_live else "图片导出与格式转换")
        self.setWindowTitle(f"WhiteSee - {kind_title}")
        self.setWindowIcon(get_app_icon(64))
        self.setFixedSize(520, 440)
        self.setStyleSheet(
            """
            QDialog { background-color: #16181F; color: #EAECEF; }
            QWidget#Card { background: rgba(255,255,255,10); border: 1px solid rgba(255,255,255,18); border-radius: 12px; }
            QLineEdit, QSpinBox, QDoubleSpinBox {
                background: rgba(255,255,255,15); border: 1px solid rgba(255,255,255,24);
                border-radius: 7px; padding: 5px 8px; color: #F8FAFC; font-size: 13px;
            }
            QCheckBox { font-size: 13px; color: #E2E8F0; spacing: 7px; background: transparent; }
            QCheckBox::indicator { width: 15px; height: 15px; border-radius: 4px; border: 1px solid rgba(255,255,255,70); background: rgba(255,255,255,12); }
            QCheckBox::indicator:checked { background: #0A84FF; border: 1px solid #0A84FF; }
            """
        )

        root = QVBoxLayout(self)
        root.setContentsMargins(18, 16, 18, 16)
        root.setSpacing(12)

        src_name = os.path.basename(src_path) if src_path else "剪贴板画面"
        hdr = QLabel(f"{kind_title} · {src_name}")
        hdr.setStyleSheet("font-size: 16px; font-weight: 600; color: #F8FAFC;")
        root.addWidget(hdr)

        card = QWidget()
        card.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        card.setObjectName("Card")
        c_lay = QVBoxLayout(card)
        c_lay.setContentsMargins(14, 12, 14, 12)
        c_lay.setSpacing(10)

        # Target format choices based on source media kind
        self.cmb_fmt = QComboBox()
        if self._is_video or self._is_live:
            targets = [
                ("GIF 动图 (.gif)", "gif"),
                ("WebP 动图 (.webp)", "webp_anim"),
                ("MP4 视频 (H.264)", "mp4"),
                ("MOV 视频", "mov"),
                ("当前帧导出为 PNG（无损）", "png"),
                ("当前帧导出为 JPEG", "jpg"),
                ("实况照片组 (JPG + MOV 同名配对)", "live_pair"),
                ("分离为独立照片 + MP4 视频", "live_split"),
            ]
        else:
            targets = list(EXPORT_FORMATS) + [("生成 MP4 短视频 (.mp4)", "mp4")]
        for label, key in targets:
            self.cmb_fmt.addItem(label, key)
        self.cmb_fmt.currentIndexChanged.connect(self._sync_controls)

        r_fmt = QHBoxLayout()
        r_fmt.addWidget(QLabel("目标格式"))
        r_fmt.addStretch(1)
        self.cmb_fmt.setFixedWidth(260)
        r_fmt.addWidget(self.cmb_fmt)
        c_lay.addLayout(r_fmt)

        # Quality slider
        self.row_q = QWidget()
        self.row_q.setStyleSheet("background: transparent;")
        r_q = QHBoxLayout(self.row_q)
        r_q.setContentsMargins(0, 0, 0, 0)
        self.lbl_q = QLabel("画质 (92%)")
        r_q.addWidget(self.lbl_q)
        r_q.addStretch(1)
        self.slider_q = QSlider(Qt.Orientation.Horizontal)
        self.slider_q.setRange(30, 100)
        self.slider_q.setValue(92)
        self.slider_q.setFixedWidth(220)
        self.slider_q.valueChanged.connect(lambda v: self.lbl_q.setText(f"画质 ({v}%)"))
        r_q.addWidget(self.slider_q)
        c_lay.addWidget(self.row_q)

        # GIF/WebP FPS
        self.row_fps = QWidget()
        self.row_fps.setStyleSheet("background: transparent;")
        r_fps = QHBoxLayout(self.row_fps)
        r_fps.setContentsMargins(0, 0, 0, 0)
        r_fps.addWidget(QLabel("动图帧率 (FPS)"))
        r_fps.addStretch(1)
        self.spin_fps = QSpinBox()
        self.spin_fps.setRange(2, 30)
        self.spin_fps.setValue(15)
        self.spin_fps.setSuffix(" fps")
        r_fps.addWidget(self.spin_fps)
        c_lay.addWidget(self.row_fps)

        # Static Image -> MP4 duration
        self.row_dur = QWidget()
        self.row_dur.setStyleSheet("background: transparent;")
        r_dur = QHBoxLayout(self.row_dur)
        r_dur.setContentsMargins(0, 0, 0, 0)
        r_dur.addWidget(QLabel("生成视频时长"))
        r_dur.addStretch(1)
        self.spin_dur = QDoubleSpinBox()
        self.spin_dur.setRange(0.5, 30.0)
        self.spin_dur.setSingleStep(0.5)
        self.spin_dur.setValue(3.0)
        self.spin_dur.setSuffix(" 秒")
        r_dur.addWidget(self.spin_dur)
        c_lay.addWidget(self.row_dur)

        # Max edge resize
        r_sz = QHBoxLayout()
        self.chk_resize = QCheckBox("限制最长边像素")
        r_sz.addWidget(self.chk_resize)
        r_sz.addStretch(1)
        self.spin_edge = QSpinBox()
        self.spin_edge.setRange(128, 16384)
        self.spin_edge.setSingleStep(128)
        self.spin_edge.setValue(1080 if (self._is_video or self._is_live) else 1920)
        self.spin_edge.setSuffix(" px")
        self.spin_edge.setEnabled(False)
        self.chk_resize.toggled.connect(self.spin_edge.setEnabled)
        r_sz.addWidget(self.spin_edge)
        c_lay.addLayout(r_sz)

        # Output folder
        out_default = str(Path(default_dir or (Path(src_path).parent if src_path else Path.home() / "Pictures")))
        r_dir = QHBoxLayout()
        r_dir.setSpacing(6)
        self.edit_dir = QLineEdit(out_default)
        btn_browse = QPushButton("选择目录…")
        btn_browse.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_browse.setStyleSheet(
            "QPushButton { background: rgba(255,255,255,16); border: 1px solid rgba(255,255,255,24); border-radius: 7px; padding: 5px 10px; color: #E2E8F0; }"
            "QPushButton:hover { background: rgba(255,255,255,28); }"
        )
        btn_browse.clicked.connect(self._pick_dir)
        r_dir.addWidget(self.edit_dir, 1)
        r_dir.addWidget(btn_browse)
        c_lay.addLayout(r_dir)

        note = QLabel("自动生成不重名副本，原文件保持不变；转换完成后将直接在资源管理器定位结果。")
        note.setWordWrap(True)
        note.setStyleSheet("font-size: 11px; color: #94A3B8; background: transparent;")
        c_lay.addWidget(note)
        root.addWidget(card)

        self.progress = QProgressBar()
        self.progress.setRange(0, 100)
        self.progress.setValue(0)
        self.progress.setStyleSheet(
            "QProgressBar { background: rgba(255,255,255,14); border: none; border-radius: 6px; height: 16px; text-align: center; color: #F8FAFC; font-size: 11px; }"
            "QProgressBar::chunk { background: #0A84FF; border-radius: 6px; }"
        )
        root.addWidget(self.progress)

        self.lbl_status = QLabel("")
        self.lbl_status.setStyleSheet("font-size: 12px; color: #93C5FD;")
        root.addWidget(self.lbl_status)

        foot = QHBoxLayout()
        foot.addStretch(1)
        self.btn_close = QPushButton("关闭")
        self.btn_close.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_close.setStyleSheet(
            "QPushButton { background: rgba(255,255,255,14); border: 1px solid rgba(255,255,255,22); border-radius: 8px; padding: 7px 16px; color: #E2E8F0; }"
        )
        self.btn_close.clicked.connect(self.reject)

        self.btn_start = QPushButton("开始转换并保存")
        self.btn_start.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_start.setStyleSheet(
            "QPushButton { background: #0A84FF; border: none; border-radius: 8px; padding: 7px 20px; color: #FFF; font-weight: 600; }"
            "QPushButton:hover { background: #1E90FF; }"
        )
        self.btn_start.clicked.connect(self._start)
        foot.addWidget(self.btn_close)
        foot.addWidget(self.btn_start)
        root.addLayout(foot)
        self._sync_controls()

    def showEvent(self, event) -> None:
        super().showEvent(event)
        apply_windows_dwm_style(int(self.winId()), rounded=True)

    def _pick_dir(self) -> None:
        d = QFileDialog.getExistingDirectory(self, "选择输出目录", self.edit_dir.text())
        if d:
            self.edit_dir.setText(os.path.normpath(d))

    def _sync_controls(self) -> None:
        fmt = self.cmb_fmt.currentData() or "png"
        self.row_q.setVisible(fmt in ("jpg", "webp", "webp_anim", "live_pair", "live_split"))
        self.row_fps.setVisible(fmt in ("gif", "webp_anim"))
        self.row_dur.setVisible(fmt == "mp4" and not self._is_video and not self._is_live)

    def _start(self) -> None:
        out_dir = self.edit_dir.text().strip()
        if not out_dir:
            return
        fmt = self.cmb_fmt.currentData() or "png"
        stem = Path(self._src_path).stem if self._src_path else "WhiteSee_转换"
        if fmt in ("live_pair", "live_split"):
            dst = Path(out_dir)
        else:
            ext = _TARGET_EXT_MAP.get(fmt, "png")
            dst = unique_output_path(out_dir, f"{stem}_WhiteSee", ext)

        self.btn_start.setEnabled(False)
        self.progress.setValue(8)
        self.lbl_status.setText("正在转换，请稍候…")
        kwargs = dict(
            src_path=self._src_path,
            dst_path=dst,
            target_fmt=fmt,
            live_video_path=self._live_video,
            current_frame=self._frame,
            quality=self.slider_q.value(),
            max_edge=self.spin_edge.value() if self.chk_resize.isChecked() else 0,
            fps=self.spin_fps.value(),
            image_duration_sec=float(self.spin_dur.value()),
        )
        from ..core.thread_utils import retire_qthread

        retire_qthread(self._worker, wait_ms=200)
        self._worker = _ConvertWorker(kwargs)
        self._worker.progress.connect(self.progress.setValue)
        self._worker.done.connect(self._on_done)
        self._worker.start()

    def reject(self) -> None:
        from ..core.thread_utils import retire_qthread

        retire_qthread(self._worker, wait_ms=200)
        self._worker = None
        super().reject()

    def closeEvent(self, event) -> None:
        from ..core.thread_utils import retire_qthread

        retire_qthread(self._worker, wait_ms=200)
        self._worker = None
        super().closeEvent(event)

    def _on_done(self, ok: bool, msg: str) -> None:
        self._worker = None
        self.btn_start.setEnabled(True)
        if ok:
            self.progress.setValue(100)
            self.lbl_status.setText(f"✅ 转换完成：{os.path.basename(msg)}")
            reveal_in_explorer(msg)
        else:
            self.lbl_status.setText(f"❌ {msg}")


class BatchConvertDialog(QDialog):
    """Batch convert & resize images in the current browsing list without overwriting originals."""

    def __init__(self, image_paths: list[str], default_dir: str, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._paths = list(image_paths)
        self._worker: _BatchConvertWorker | None = None
        self.setWindowTitle(f"WhiteSee - 批量转换与缩放（共 {len(self._paths)} 项）")
        self.setWindowIcon(get_app_icon(64))
        self.setFixedSize(520, 410)
        self.setStyleSheet(
            """
            QDialog { background-color: #16181F; color: #EAECEF; }
            QWidget#Card {
                background: rgba(255, 255, 255, 10);
                border: 1px solid rgba(255, 255, 255, 18);
                border-radius: 12px;
            }
            QLineEdit, QSpinBox {
                background: rgba(255, 255, 255, 15);
                border: 1px solid rgba(255, 255, 255, 24);
                border-radius: 7px;
                padding: 5px 8px;
                color: #F8FAFC;
                font-size: 13px;
            }
            QCheckBox { font-size: 13px; color: #E2E8F0; spacing: 7px; background: transparent; }
            QCheckBox::indicator { width: 15px; height: 15px; border-radius: 4px; border: 1px solid rgba(255,255,255,70); background: rgba(255,255,255,12); }
            QCheckBox::indicator:checked { background: #0A84FF; border: 1px solid #0A84FF; }
            """
        )

        root = QVBoxLayout(self)
        root.setContentsMargins(18, 16, 18, 16)
        root.setSpacing(12)

        hdr = QLabel(f"批量转换与缩放（当前列表 {len(self._paths)} 个文件）")
        hdr.setStyleSheet("font-size: 16px; font-weight: 600; color: #F8FAFC;")
        root.addWidget(hdr)

        card = QWidget()
        card.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        card.setObjectName("Card")
        c_lay = QVBoxLayout(card)
        c_lay.setContentsMargins(14, 12, 14, 12)
        c_lay.setSpacing(11)

        r_fmt = QHBoxLayout()
        r_fmt.addWidget(QLabel("输出格式"))
        r_fmt.addStretch(1)
        self.cmb_fmt = QComboBox()
        for label, ext in EXPORT_FORMATS:
            self.cmb_fmt.addItem(label, ext)
        self.cmb_fmt.addItem("MP4 视频 (.mp4)", "mp4")
        self.cmb_fmt.setFixedWidth(250)
        r_fmt.addWidget(self.cmb_fmt)
        c_lay.addLayout(r_fmt)

        r_q = QHBoxLayout()
        self.lbl_q = QLabel("图像质量 (92%)")
        r_q.addWidget(self.lbl_q)
        r_q.addStretch(1)
        self.slider_q = QSlider(Qt.Orientation.Horizontal)
        self.slider_q.setRange(30, 100)
        self.slider_q.setValue(92)
        self.slider_q.setFixedWidth(220)
        self.slider_q.valueChanged.connect(lambda v: self.lbl_q.setText(f"图像质量 ({v}%)"))
        r_q.addWidget(self.slider_q)
        c_lay.addLayout(r_q)

        r_sz = QHBoxLayout()
        self.chk_resize = QCheckBox("限制最长边像素（等比缩小大图）")
        r_sz.addWidget(self.chk_resize)
        r_sz.addStretch(1)
        self.spin_edge = QSpinBox()
        self.spin_edge.setRange(128, 16384)
        self.spin_edge.setSingleStep(256)
        self.spin_edge.setValue(1920)
        self.spin_edge.setSuffix(" px")
        self.spin_edge.setEnabled(False)
        self.chk_resize.toggled.connect(self.spin_edge.setEnabled)
        r_sz.addWidget(self.spin_edge)
        c_lay.addLayout(r_sz)

        out_default = str(Path(default_dir or Path.home() / "Pictures") / "WhiteSee_批量导出")
        r_dir = QHBoxLayout()
        r_dir.setSpacing(6)
        self.edit_dir = QLineEdit(out_default)
        btn_browse = QPushButton("选择目录…")
        btn_browse.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_browse.setStyleSheet(
            "QPushButton { background: rgba(255,255,255,16); border: 1px solid rgba(255,255,255,24); border-radius: 7px; padding: 5px 10px; color: #E2E8F0; }"
            "QPushButton:hover { background: rgba(255,255,255,28); }"
        )
        btn_browse.clicked.connect(self._pick_dir)
        r_dir.addWidget(self.edit_dir, 1)
        r_dir.addWidget(btn_browse)
        c_lay.addLayout(r_dir)

        note = QLabel("说明：处理当前列表中的原文件（支持图片与视频转静态帧/MP4），遇到重名自动追加「_副本」后缀，绝不覆盖原文件。")
        note.setWordWrap(True)
        note.setStyleSheet("font-size: 11px; color: #94A3B8; background: transparent;")
        c_lay.addWidget(note)
        root.addWidget(card)

        self.progress = QProgressBar()
        self.progress.setRange(0, max(1, len(self._paths)))
        self.progress.setValue(0)
        self.progress.setTextVisible(True)
        self.progress.setStyleSheet(
            """
            QProgressBar { background: rgba(255,255,255,14); border: none; border-radius: 6px; height: 16px; text-align: center; color: #F8FAFC; font-size: 11px; }
            QProgressBar::chunk { background: #0A84FF; border-radius: 6px; }
            """
        )
        root.addWidget(self.progress)

        self.lbl_status = QLabel("")
        self.lbl_status.setStyleSheet("font-size: 12px; color: #93C5FD;")
        root.addWidget(self.lbl_status)

        foot = QHBoxLayout()
        foot.addStretch(1)
        self.btn_close = QPushButton("关闭")
        self.btn_close.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_close.setStyleSheet(
            "QPushButton { background: rgba(255,255,255,14); border: 1px solid rgba(255,255,255,22); border-radius: 8px; padding: 7px 16px; color: #E2E8F0; }"
        )
        self.btn_close.clicked.connect(self.reject)

        self.btn_start = QPushButton("开始批量导出")
        self.btn_start.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_start.setStyleSheet(
            "QPushButton { background: #0A84FF; border: none; border-radius: 8px; padding: 7px 20px; color: #FFF; font-weight: 600; }"
            "QPushButton:hover { background: #1E90FF; }"
        )
        self.btn_start.clicked.connect(self._run_batch)
        foot.addWidget(self.btn_close)
        foot.addWidget(self.btn_start)
        root.addLayout(foot)

    def showEvent(self, event) -> None:
        super().showEvent(event)
        apply_windows_dwm_style(int(self.winId()), rounded=True)

    def _pick_dir(self) -> None:
        d = QFileDialog.getExistingDirectory(self, "选择导出目录", self.edit_dir.text())
        if d:
            self.edit_dir.setText(os.path.normpath(d))

    def _run_batch(self) -> None:
        from ..core.thread_utils import retire_qthread

        out_dir = self.edit_dir.text().strip()
        if not out_dir:
            return
        ext = self.cmb_fmt.currentData() or "png"
        quality = self.slider_q.value()
        max_edge = self.spin_edge.value() if self.chk_resize.isChecked() else 0

        retire_qthread(self._worker, wait_ms=200)
        self.btn_start.setEnabled(False)
        self._worker = _BatchConvertWorker(self._paths, out_dir, ext, quality, max_edge)
        self._worker.progress.connect(self._on_batch_progress)
        self._worker.done.connect(self._on_batch_done)
        self._worker.start()

    def _on_batch_progress(self, idx: int, total: int, name: str) -> None:
        self.progress.setValue(idx)
        if idx < total:
            self.lbl_status.setText(f"正在处理 ({idx + 1}/{total}): {name}")

    def _on_batch_done(self, ok_cnt: int, total: int, last_saved: str) -> None:
        self._worker = None
        self.lbl_status.setText(f"✅ 批量导出完成：成功 {ok_cnt} / {total} 项")
        self.btn_start.setEnabled(True)
        if last_saved:
            reveal_in_explorer(last_saved)

    def reject(self) -> None:
        from ..core.thread_utils import retire_qthread

        retire_qthread(self._worker, wait_ms=200)
        self._worker = None
        super().reject()

    def closeEvent(self, event) -> None:
        from ..core.thread_utils import retire_qthread

        retire_qthread(self._worker, wait_ms=200)
        self._worker = None
        super().closeEvent(event)
