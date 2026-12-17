"""Floating dark-glass Crop Control Bar modeled after macOS WhiteSee v1.10.1 CropControls."""

from __future__ import annotations

from PySide6.QtCore import QSize, Qt, Signal
from PySide6.QtGui import QColor, QIntValidator, QPainter
from PySide6.QtWidgets import (
    QCheckBox,
    QComboBox,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from ..core.crop_engine import CROP_ASPECT_PRESETS
from .theme import get_icon, paint_frosted_panel


class CropControlBar(QWidget):
    """Interactive crop toolbar with aspect presets, pixel dimensions, grid toggle, and trim transparent border."""

    aspect_changed = Signal(str, float, float)  # preset_key, custom_w, custom_h
    swap_orientation_clicked = Signal()
    dimensions_submitted = Signal(int, int, bool)  # w, h, driving_width
    trim_transparent_clicked = Signal(int)  # padding_px
    grid_toggled = Signal(bool)
    reset_clicked = Signal()
    cancel_clicked = Signal()
    apply_clicked = Signal()

    def __init__(self, show_grid: bool = True, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setObjectName("CropControlBar")
        self.setStyleSheet(
            """
            QWidget#CropControlBar { background: transparent; border: none; }
            QLineEdit {
                background: rgba(255, 255, 255, 15);
                border: 1px solid rgba(255, 255, 255, 26);
                border-radius: 6px;
                padding: 3px 6px;
                color: #F8FAFC;
                font-size: 12px;
            }
            QLineEdit:focus { border: 1px solid #0A84FF; }
            """
        )

        root = QVBoxLayout(self)
        root.setContentsMargins(14, 10, 14, 10)
        root.setSpacing(8)

        # Row 1: Title, WxH live readout, Show Grid, Reset, Cancel, Apply
        r1 = QHBoxLayout()
        r1.setSpacing(8)

        ico = QPushButton()
        ico.setIcon(get_icon("crop", "#60A5FA", 16))
        ico.setIconSize(QSize(16, 16))
        ico.setFixedSize(20, 20)
        ico.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        ico.setStyleSheet("background: transparent; border: none;")
        r1.addWidget(ico)

        lbl_t = QLabel("裁剪")
        lbl_t.setStyleSheet("font-size: 13px; font-weight: 600; color: #F8FAFC; background: transparent;")
        r1.addWidget(lbl_t)

        self.lbl_pixels = QLabel("0 × 0 px")
        self.lbl_pixels.setStyleSheet(
            "font-size: 12px; font-weight: 600; color: #93C5FD; background: rgba(10,132,255,32); "
            "border-radius: 6px; padding: 2px 8px;"
        )
        r1.addWidget(self.lbl_pixels)

        r1.addStretch(1)

        self.chk_grid = QCheckBox("显示九宫格")
        self.chk_grid.setChecked(show_grid)
        self.chk_grid.setStyleSheet("font-size: 12px; color: #CBD5E1; background: transparent;")
        self.chk_grid.toggled.connect(self.grid_toggled.emit)
        r1.addWidget(self.chk_grid)

        btn_reset = self._sec_btn("重置选区")
        btn_reset.clicked.connect(self.reset_clicked.emit)
        r1.addWidget(btn_reset)

        btn_cancel = self._sec_btn("取消 (Esc)")
        btn_cancel.clicked.connect(self.cancel_clicked.emit)
        r1.addWidget(btn_cancel)

        btn_apply = QPushButton(" 应用裁剪 (Enter)")
        btn_apply.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_apply.setStyleSheet(
            """
            QPushButton {
                background: #0A84FF; color: #FFFFFF; border: none; border-radius: 8px;
                padding: 5px 14px; font-size: 12px; font-weight: 600;
            }
            QPushButton:hover { background: #1E90FF; }
            """
        )
        btn_apply.clicked.connect(self.apply_clicked.emit)
        r1.addWidget(btn_apply)
        root.addLayout(r1)

        # Row 2: Aspect ratio, swap H/V, Custom ratio, Pixel W x H, Trim transparent border
        r2 = QHBoxLayout()
        r2.setSpacing(7)

        r2.addWidget(self._muted_lbl("比例"))
        self.cmb_aspect = QComboBox()
        self.cmb_aspect.setFixedWidth(104)
        for key, label, _ in CROP_ASPECT_PRESETS:
            self.cmb_aspect.addItem(label, key)
        self.cmb_aspect.currentIndexChanged.connect(self._on_aspect_changed)
        r2.addWidget(self.cmb_aspect)

        self.btn_swap = QPushButton()
        self.btn_swap.setIcon(get_icon("swap", "#E2E8F0", 15))
        self.btn_swap.setIconSize(QSize(15, 15))
        self.btn_swap.setFixedSize(28, 28)
        self.btn_swap.setToolTip("切换横竖比例")
        self.btn_swap.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_swap.setStyleSheet(
            "QPushButton { background: rgba(255,255,255,16); border: 1px solid rgba(255,255,255,22); border-radius: 7px; }"
            "QPushButton:hover { background: rgba(255,255,255,28); }"
        )
        self.btn_swap.clicked.connect(self.swap_orientation_clicked.emit)
        r2.addWidget(self.btn_swap)

        # Custom ratio mini-inputs (visible only when 'custom' selected)
        self.custom_box = QWidget()
        self.custom_box.setStyleSheet("background: transparent;")
        cb_lay = QHBoxLayout(self.custom_box)
        cb_lay.setContentsMargins(0, 0, 0, 0)
        cb_lay.setSpacing(4)
        self.edit_cw = QLineEdit("5")
        self.edit_cw.setFixedWidth(36)
        self.edit_cw.setValidator(QIntValidator(1, 9999, self))
        self.edit_ch = QLineEdit("4")
        self.edit_ch.setFixedWidth(36)
        self.edit_ch.setValidator(QIntValidator(1, 9999, self))
        self.edit_cw.returnPressed.connect(self._on_aspect_changed)
        self.edit_ch.returnPressed.connect(self._on_aspect_changed)
        btn_use_c = self._sec_btn("锁定")
        btn_use_c.clicked.connect(self._on_aspect_changed)
        cb_lay.addWidget(self.edit_cw)
        cb_lay.addWidget(self._muted_lbl(":"))
        cb_lay.addWidget(self.edit_ch)
        cb_lay.addWidget(btn_use_c)
        self.custom_box.hide()
        r2.addWidget(self.custom_box)

        r2.addWidget(self._muted_lbl("宽"))
        self.edit_w = QLineEdit()
        self.edit_w.setFixedWidth(56)
        self.edit_w.setValidator(QIntValidator(1, 65535, self))
        self.edit_w.returnPressed.connect(lambda: self._submit_dims(True))
        r2.addWidget(self.edit_w)

        r2.addWidget(self._muted_lbl("× 高"))
        self.edit_h = QLineEdit()
        self.edit_h.setFixedWidth(56)
        self.edit_h.setValidator(QIntValidator(1, 65535, self))
        self.edit_h.returnPressed.connect(lambda: self._submit_dims(False))
        r2.addWidget(self.edit_h)

        btn_set_sz = self._sec_btn("设置尺寸")
        btn_set_sz.clicked.connect(lambda: self._submit_dims(True))
        r2.addWidget(btn_set_sz)

        r2.addStretch(1)

        btn_trim = QPushButton(" 去透明边")
        btn_trim.setIcon(get_icon("trim", "#93C5FD", 15))
        btn_trim.setToolTip("去除外围完全透明空白，保留极淡半透明阴影")
        btn_trim.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_trim.setStyleSheet(
            """
            QPushButton {
                background: rgba(10, 132, 255, 28); color: #BFDBFE;
                border: 1px solid rgba(10, 132, 255, 72); border-radius: 7px;
                padding: 4px 10px; font-size: 12px; font-weight: 500;
            }
            QPushButton:hover { background: rgba(10, 132, 255, 65); color: #FFFFFF; }
            """
        )
        btn_trim.clicked.connect(self._on_trim)
        r2.addWidget(btn_trim)

        r2.addWidget(self._muted_lbl("留边"))
        self.cmb_pad = QComboBox()
        self.cmb_pad.setEditable(True)
        self.cmb_pad.setFixedWidth(68)
        for p in (0, 8, 16, 32, 64):
            self.cmb_pad.addItem(f"{p} px", p)
        r2.addWidget(self.cmb_pad)

        root.addLayout(r2)

        self.lbl_notice = QLabel("拖边角调整 · 框内拖动 · Alt+拖动重画 · 方向键微调 (Shift 10px) · Enter 应用")
        self.lbl_notice.setStyleSheet("font-size: 11px; color: rgba(148, 163, 184, 200); background: transparent;")
        root.addWidget(self.lbl_notice)

        self.adjustSize()

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        paint_frosted_panel(self, p, radius=16.0, tint=QColor(12, 13, 17, 204), border_alpha=36)

    @staticmethod
    def _muted_lbl(txt: str) -> QLabel:
        lbl = QLabel(txt)
        lbl.setStyleSheet("font-size: 12px; color: #94A3B8; background: transparent;")
        return lbl

    @staticmethod
    def _sec_btn(txt: str) -> QPushButton:
        b = QPushButton(txt)
        b.setCursor(Qt.CursorShape.PointingHandCursor)
        b.setStyleSheet(
            """
            QPushButton {
                background: rgba(255, 255, 255, 15); color: #E2E8F0;
                border: 1px solid rgba(255, 255, 255, 22); border-radius: 7px;
                padding: 4px 10px; font-size: 12px;
            }
            QPushButton:hover { background: rgba(255, 255, 255, 28); }
            """
        )
        return b

    def update_crop_readout(self, w: int, h: int) -> None:
        self.lbl_pixels.setText(f"{w} × {h} px")
        if not self.edit_w.hasFocus():
            self.edit_w.setText(str(w))
        if not self.edit_h.hasFocus():
            self.edit_h.setText(str(h))

    def set_notice(self, text: str, highlight: bool = False) -> None:
        self.lbl_notice.setText(text)
        col = "#FBBF24" if highlight else "rgba(148, 163, 184, 200)"
        self.lbl_notice.setStyleSheet(f"font-size: 11px; color: {col}; background: transparent;")

    def reset_aspect_to_free(self) -> None:
        self.cmb_aspect.blockSignals(True)
        self.cmb_aspect.setCurrentIndex(0)
        self.cmb_aspect.blockSignals(False)
        self.custom_box.hide()

    def _on_aspect_changed(self) -> None:
        key = self.cmb_aspect.currentData() or "free"
        self.custom_box.setVisible(key == "custom")
        cw = float(self.edit_cw.text() or "1")
        ch = float(self.edit_ch.text() or "1")
        self.aspect_changed.emit(key, max(1.0, cw), max(1.0, ch))
        self.adjustSize()

    def _submit_dims(self, driving_w: bool) -> None:
        try:
            w = max(1, int(self.edit_w.text() or "1"))
            h = max(1, int(self.edit_h.text() or "1"))
            self.dimensions_submitted.emit(w, h, driving_w)
        except ValueError:
            pass

    def _on_trim(self) -> None:
        raw = self.cmb_pad.currentText().replace("px", "").strip()
        try:
            pad = max(0, int(raw))
        except ValueError:
            pad = 0
        self.trim_transparent_clicked.emit(pad)
