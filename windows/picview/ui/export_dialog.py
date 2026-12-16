"""Single-image Export Copy helper and Batch Convert & Resize dialog (Ctrl+S / Ctrl+Shift+S)."""

from __future__ import annotations

import os
from pathlib import Path

from PySide6.QtCore import Qt
from PySide6.QtWidgets import (
    QApplication,
    QCheckBox,
    QComboBox,
    QDialog,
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
from ..core.image_loader import load_image_sync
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


class BatchConvertDialog(QDialog):
    """Batch convert & resize images in the current browsing list without overwriting originals."""

    def __init__(self, image_paths: list[str], default_dir: str, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._paths = list(image_paths)
        self.setWindowTitle(f"WhiteSee - 批量转换与缩放（共 {len(self._paths)} 张）")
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

        hdr = QLabel(f"批量转换与缩放（当前列表 {len(self._paths)} 张原图）")
        hdr.setStyleSheet("font-size: 16px; font-weight: 600; color: #F8FAFC;")
        root.addWidget(hdr)

        card = QWidget()
        card.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        card.setObjectName("Card")
        c_lay = QVBoxLayout(card)
        c_lay.setContentsMargins(14, 12, 14, 12)
        c_lay.setSpacing(11)

        # Format row
        r_fmt = QHBoxLayout()
        r_fmt.addWidget(QLabel("输出格式"))
        r_fmt.addStretch(1)
        self.cmb_fmt = QComboBox()
        for label, ext in EXPORT_FORMATS:
            self.cmb_fmt.addItem(label, ext)
        self.cmb_fmt.setFixedWidth(250)
        r_fmt.addWidget(self.cmb_fmt)
        c_lay.addLayout(r_fmt)

        # Quality row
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

        # Resize row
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

        # Output dir row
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

        note = QLabel("说明：处理当前列表中的原图，输出文件名遇到重名会自动追加「_副本」后缀，绝不覆盖原图。")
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
        out_dir = self.edit_dir.text().strip()
        if not out_dir:
            return
        ext = self.cmb_fmt.currentData() or "png"
        quality = self.slider_q.value()
        max_edge = self.spin_edge.value() if self.chk_resize.isChecked() else 0

        self.btn_start.setEnabled(False)
        ok_cnt = 0
        last_saved = ""
        for i, src in enumerate(self._paths):
            self.lbl_status.setText(f"正在处理 ({i + 1}/{len(self._paths)}): {os.path.basename(src)}")
            QApplication.processEvents()
            loaded = load_image_sync(src)
            if not loaded.error and not loaded.qimage.isNull():
                dest = unique_output_path(out_dir, Path(src).stem, ext)
                ok, saved = save_exported_qimage(loaded.qimage, dest, ext, quality=quality, max_edge=max_edge)
                if ok:
                    ok_cnt += 1
                    last_saved = saved
            self.progress.setValue(i + 1)

        self.lbl_status.setText(f"✅ 批量导出完成：成功 {ok_cnt} / {len(self._paths)} 张")
        self.btn_start.setEnabled(True)
        if last_saved:
            reveal_in_explorer(last_saved)
