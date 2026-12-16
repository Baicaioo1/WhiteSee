"""Floating frosted OCR results drawer with language switching and one-click copy."""

from __future__ import annotations

from PySide6.QtCore import QPoint, QSize, Qt, Signal
from PySide6.QtGui import QGuiApplication, QMouseEvent
from PySide6.QtWidgets import (
    QCheckBox,
    QComboBox,
    QHBoxLayout,
    QLabel,
    QPlainTextEdit,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from ..core.ocr_engine import OcrResult, get_available_ocr_languages
from .theme import get_icon, make_glass_panel_style


class OcrFloatingPanel(QWidget):
    """Dark frosted OCR text extraction panel overlaid inside the viewer."""

    rerun_requested = Signal(str)  # language_tag
    boxes_toggled = Signal(bool)
    closed = Signal()
    copied_feedback = Signal(str)

    def __init__(self, current_lang: str = "auto", parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        self.setFixedSize(360, 400)
        self.setObjectName("OcrPanel")
        self.setStyleSheet(f"QWidget#OcrPanel {{ {make_glass_panel_style(radius=16, alpha=236)} }}")

        lay = QVBoxLayout(self)
        lay.setContentsMargins(14, 12, 14, 12)
        lay.setSpacing(10)

        # Header
        hdr = QHBoxLayout()
        btn_hdr_icon = QPushButton()
        btn_hdr_icon.setIcon(get_icon("ocr", "#38BDF8", 18))
        btn_hdr_icon.setIconSize(QSize(18, 18))
        btn_hdr_icon.setFixedSize(20, 20)
        btn_hdr_icon.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        btn_hdr_icon.setStyleSheet("background: transparent; border: none;")
        hdr.addWidget(btn_hdr_icon)

        self.lbl_title = QLabel("离线 OCR 文字识别")
        self.lbl_title.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self.lbl_title.setStyleSheet("font-size: 14px; font-weight: 600; color: #F8FAFC; background: transparent; border: none;")
        hdr.addWidget(self.lbl_title)
        hdr.addStretch(1)

        btn_close = QPushButton()
        btn_close.setIcon(get_icon("close", "#F1F5F9", 16))
        btn_close.setIconSize(QSize(16, 16))
        btn_close.setFixedSize(26, 26)
        btn_close.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_close.setStyleSheet("QPushButton { background: transparent; border: none; border-radius: 6px; } QPushButton:hover { background: rgba(255,255,255,24); }")
        btn_close.clicked.connect(self._close)
        hdr.addWidget(btn_close)
        lay.addLayout(hdr)

        # Language & overlay toggle row
        ctrl = QHBoxLayout()
        ctrl.setSpacing(8)
        self.cmb_lang = QComboBox()
        langs = get_available_ocr_languages() or [("auto", "自动选择")]
        sel_idx = 0
        for i, (tag, name) in enumerate(langs):
            self.cmb_lang.addItem(name, tag)
            if tag == current_lang:
                sel_idx = i
        self.cmb_lang.setCurrentIndex(sel_idx)
        self.cmb_lang.currentIndexChanged.connect(self._on_lang_changed)
        ctrl.addWidget(self.cmb_lang, 1)

        self.chk_boxes = QCheckBox("显示画布框选")
        self.chk_boxes.setChecked(True)
        self.chk_boxes.setStyleSheet(
            """
            QCheckBox { background: transparent; border: none; font-size: 12px; color: #CBD5E1; spacing: 5px; }
            QCheckBox::indicator { width: 14px; height: 14px; border-radius: 4px; border: 1px solid rgba(255,255,255,65); background: rgba(255,255,255,10); }
            QCheckBox::indicator:checked { background: #0A84FF; border: 1px solid #0A84FF; }
            """
        )
        self.chk_boxes.toggled.connect(self.boxes_toggled.emit)
        ctrl.addWidget(self.chk_boxes)
        lay.addLayout(ctrl)

        self.lbl_status = QLabel("正在识别中…")
        self.lbl_status.setStyleSheet("font-size: 11px; color: #94A3B8; background: transparent; border: none;")
        lay.addWidget(self.lbl_status)

        self.text_edit = QPlainTextEdit()
        self.text_edit.setPlaceholderText("识别结果将显示在此处，也可以直接点击图片上的蓝色文字框单独复制…")
        self.text_edit.setStyleSheet(
            """
            QPlainTextEdit {
                background: rgba(12, 14, 19, 210);
                border: 1px solid rgba(255, 255, 255, 22);
                border-radius: 10px;
                padding: 10px;
                color: #F1F5F9;
                font-size: 13px;
                line-height: 1.5;
            }
            """
        )
        lay.addWidget(self.text_edit, 1)

        # Footer buttons
        foot = QHBoxLayout()
        foot.setSpacing(8)

        self.btn_copy_all = QPushButton(" 复制全部文字")
        self.btn_copy_all.setIcon(get_icon("copy", "#FFFFFF", 14))
        self.btn_copy_all.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_copy_all.setStyleSheet(
            """
            QPushButton {
                background: #0A84FF; color: #FFFFFF; border: none; border-radius: 8px;
                padding: 7px 14px; font-size: 12px; font-weight: 500;
            }
            QPushButton:hover { background: #1E90FF; }
            """
        )
        self.btn_copy_all.clicked.connect(self._copy_all)
        foot.addWidget(self.btn_copy_all, 1)

        self.btn_retry = QPushButton("重新识别")
        self.btn_retry.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_retry.setStyleSheet(
            """
            QPushButton {
                background: rgba(255, 255, 255, 16); color: #E2E8F0;
                border: 1px solid rgba(255,255,255,22); border-radius: 8px;
                padding: 7px 12px; font-size: 12px;
            }
            QPushButton:hover { background: rgba(255, 255, 255, 28); }
            """
        )
        self.btn_retry.clicked.connect(self._on_lang_changed)
        foot.addWidget(self.btn_retry)

        lay.addLayout(foot)
        self._drag_offset: QPoint | None = None

    def mousePressEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton and event.position().y() <= 44:
            self._drag_offset = event.globalPosition().toPoint() - self.pos()
            event.accept()
            return
        super().mousePressEvent(event)

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        if self._drag_offset is not None and (event.buttons() & Qt.MouseButton.LeftButton):
            new_pos = event.globalPosition().toPoint() - self._drag_offset
            if self.parentWidget():
                pw, ph = self.parentWidget().width(), self.parentWidget().height()
                new_pos.setX(max(6, min(pw - self.width() - 6, new_pos.x())))
                new_pos.setY(max(46, min(ph - self.height() - 6, new_pos.y())))
            self.move(new_pos)
            event.accept()
            return
        super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        self._drag_offset = None
        super().mouseReleaseEvent(event)

    def set_busy(self) -> None:
        self.lbl_status.setText("正在离线识别图片文字…")
        self.text_edit.setPlainText("")
        self.btn_copy_all.setEnabled(False)

    def set_result(self, result: OcrResult) -> None:
        if result.error:
            self.lbl_status.setText("识别失败")
            self.text_edit.setPlainText(result.error)
            self.btn_copy_all.setEnabled(False)
            return

        if not result.full_text.strip():
            self.lbl_status.setText(f"未检测到文字（引擎：{result.language or '默认'}）")
            self.text_edit.setPlainText("")
            self.btn_copy_all.setEnabled(False)
            return

        self.lbl_status.setText(
            f"识别到 {len(result.lines)} 行文字 · 引擎：{result.language} · 点击画布蓝框可单行复制"
        )
        self.text_edit.setPlainText(result.full_text)
        self.btn_copy_all.setEnabled(True)

    def _on_lang_changed(self) -> None:
        tag = self.cmb_lang.currentData() or "auto"
        self.rerun_requested.emit(tag)

    def _copy_all(self) -> None:
        txt = self.text_edit.toPlainText().strip()
        if txt:
            QGuiApplication.clipboard().setText(txt)
            self.copied_feedback.emit("已复制全部 OCR 文字")

    def _close(self) -> None:
        self.hide()
        self.closed.emit()
