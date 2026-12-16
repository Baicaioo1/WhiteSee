"""Collapsible frosted-glass right sidebar displaying RGB/Luminance Histogram and EXIF metadata."""

from __future__ import annotations

from PySide6.QtCore import QPointF, Qt, Signal
from PySide6.QtGui import QColor, QLinearGradient, QPainter, QPainterPath, QPen
from PySide6.QtWidgets import (
    QFrame,
    QHBoxLayout,
    QLabel,
    QPushButton,
    QScrollArea,
    QSizePolicy,
    QVBoxLayout,
    QWidget,
)

from ..core.metadata import HistogramData, ImageMetadata
from .theme import get_icon


class HistogramWidget(QWidget):
    """Smooth anti-aliased RGB + Luminance histogram curve."""

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setFixedHeight(112)
        self._data: HistogramData | None = None

    def set_data(self, data: HistogramData | None) -> None:
        self._data = data
        self.update()

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)

        rect = self.rect().adjusted(1, 1, -1, -1)
        bg_path = QPainterPath()
        bg_path.addRoundedRect(rect, 10, 10)
        p.fillPath(bg_path, QColor(14, 16, 21, 210))
        p.setPen(QPen(QColor(255, 255, 255, 22), 1))
        p.drawPath(bg_path)

        # Subtle vertical grid guides
        p.setPen(QPen(QColor(255, 255, 255, 14), 1))
        for frac in (0.25, 0.5, 0.75):
            gx = rect.left() + rect.width() * frac
            p.drawLine(QPointF(gx, rect.top() + 6), QPointF(gx, rect.bottom() - 6))

        if self._data is None:
            p.setPen(QColor(148, 163, 184, 150))
            p.drawText(rect, Qt.AlignmentFlag.AlignCenter, "无直方图数据")
            return

        pad_x = 8.0
        pad_y = 8.0
        w = rect.width() - pad_x * 2
        h = rect.height() - pad_y * 2
        base_y = rect.bottom() - pad_y

        channels = [
            (self._data.luma, QColor(226, 232, 240, 55), QColor(226, 232, 240, 130)),
            (self._data.red, QColor(248, 113, 113, 72), QColor(248, 113, 113, 210)),
            (self._data.green, QColor(74, 222, 128, 72), QColor(74, 222, 128, 210)),
            (self._data.blue, QColor(96, 165, 250, 72), QColor(96, 165, 250, 210)),
        ]

        p.setClipPath(bg_path)
        for arr, fill_col, stroke_col in channels:
            # Sample every 2 bins for silky curves
            path = QPainterPath()
            path.moveTo(rect.left() + pad_x, base_y)
            for i in range(0, 256, 2):
                x = rect.left() + pad_x + (i / 255.0) * w
                y = base_y - float(arr[i]) * h
                path.lineTo(x, y)
            path.lineTo(rect.left() + pad_x + w, base_y)
            path.closeSubpath()

            grad = QLinearGradient(0, rect.top() + pad_y, 0, base_y)
            grad.setColorAt(0.0, fill_col)
            c_bot = QColor(fill_col)
            c_bot.setAlpha(12)
            grad.setColorAt(1.0, c_bot)
            p.fillPath(path, grad)
            p.setPen(QPen(stroke_col, 1.1))
            p.drawPath(path)


class InfoPanel(QWidget):
    """Right-hand frosted EXIF & file inspector sidebar."""

    close_requested = Signal()
    reveal_requested = Signal()
    copy_path_requested = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        self.setFixedWidth(308)
        self.setObjectName("InfoPanel")
        self.setStyleSheet(
            """
            QWidget#InfoPanel {
                background-color: rgba(20, 22, 29, 232);
                border-left: 1px solid rgba(255, 255, 255, 24);
            }
            """
        )

        root = QVBoxLayout(self)
        root.setContentsMargins(14, 52, 14, 14)
        root.setSpacing(10)

        # Header
        top = QHBoxLayout()
        lbl_hdr = QLabel("图片信息与 EXIF")
        lbl_hdr.setStyleSheet("font-size: 14px; font-weight: 600; color: #F8FAFC; background: transparent;")
        top.addWidget(lbl_hdr)
        top.addStretch(1)

        btn_x = QPushButton()
        btn_x.setIcon(get_icon("close", "#CBD5E1", 14))
        btn_x.setFixedSize(26, 26)
        btn_x.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_x.setStyleSheet("QPushButton { background: transparent; border: none; border-radius: 6px; } QPushButton:hover { background: rgba(255,255,255,24); }")
        btn_x.clicked.connect(self.close_requested.emit)
        top.addWidget(btn_x)
        root.addLayout(top)

        # Histogram
        self.histogram = HistogramWidget()
        root.addWidget(self.histogram)

        # Scrollable metadata cards
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        scroll.setStyleSheet("background: transparent;")

        self._body = QWidget()
        self._body.setStyleSheet("background: transparent;")
        self._body_lay = QVBoxLayout(self._body)
        self._body_lay.setContentsMargins(0, 4, 2, 8)
        self._body_lay.setSpacing(10)
        self._body_lay.addStretch(1)

        scroll.setWidget(self._body)
        root.addWidget(scroll, 1)

        # Quick action buttons at bottom
        act_row = QHBoxLayout()
        act_row.setSpacing(8)
        self.btn_reveal = QPushButton(" 定位文件")
        self.btn_reveal.setIcon(get_icon("external", "#E2E8F0", 14))
        self.btn_reveal.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_reveal.setStyleSheet(self._btn_qss())
        self.btn_reveal.clicked.connect(self.reveal_requested.emit)

        self.btn_copy_path = QPushButton(" 复制路径")
        self.btn_copy_path.setIcon(get_icon("copy", "#E2E8F0", 14))
        self.btn_copy_path.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_copy_path.setStyleSheet(self._btn_qss())
        self.btn_copy_path.clicked.connect(self.copy_path_requested.emit)

        act_row.addWidget(self.btn_reveal)
        act_row.addWidget(self.btn_copy_path)
        root.addLayout(act_row)

    @staticmethod
    def _btn_qss() -> str:
        return """
        QPushButton {
            background: rgba(255, 255, 255, 16);
            border: 1px solid rgba(255, 255, 255, 22);
            border-radius: 8px;
            padding: 7px 10px;
            color: #E2E8F0;
            font-size: 12px;
        }
        QPushButton:hover { background: rgba(255, 255, 255, 28); }
        """

    def _clear_cards(self) -> None:
        while self._body_lay.count() > 1:
            item = self._body_lay.takeAt(0)
            w = item.widget()
            if w is not None:
                w.hide()
                w.setParent(None)
                w.deleteLater()

    def _add_card(self, title: str, rows: list[tuple[str, str]]) -> None:
        valid = [(k, v) for k, v in rows if v]
        if not valid:
            return
        card = QWidget()
        card.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        card.setObjectName("MetaCard")
        card.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Maximum)
        card.setStyleSheet(
            """
            QWidget#MetaCard {
                background: rgba(255, 255, 255, 11);
                border: 1px solid rgba(255, 255, 255, 18);
                border-radius: 10px;
            }
            """
        )
        c_lay = QVBoxLayout(card)
        c_lay.setContentsMargins(11, 9, 11, 9)
        c_lay.setSpacing(6)

        hdr = QLabel(title)
        hdr.setStyleSheet("font-size: 11px; font-weight: 600; color: #60A5FA; border: none; background: transparent;")
        c_lay.addWidget(hdr)

        for label, value in valid:
            row = QHBoxLayout()
            row.setSpacing(8)
            lk = QLabel(label)
            lk.setStyleSheet("font-size: 12px; color: rgba(203, 213, 225, 155); border: none; background: transparent;")
            lk.setFixedWidth(74)
            lv = QLabel(value)
            lv.setWordWrap(True)
            lv.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
            lv.setStyleSheet("font-size: 12px; color: #F1F5F9; border: none; background: transparent;")
            row.addWidget(lk, 0, Qt.AlignmentFlag.AlignTop)
            row.addWidget(lv, 1)
            c_lay.addLayout(row)

        self._body_lay.insertWidget(self._body_lay.count() - 1, card)
        card.show()

    def update_metadata(self, meta: ImageMetadata, hist: HistogramData | None) -> None:
        self.histogram.set_data(hist)
        self._clear_cards()

        # Quick photography exposure pills if present
        quick_pills = [x for x in (meta.focal_length, meta.aperture, meta.shutter_speed, meta.iso) if x]
        if quick_pills:
            pill_bar = QWidget()
            pill_bar.setStyleSheet("background: transparent;")
            p_lay = QHBoxLayout(pill_bar)
            p_lay.setContentsMargins(0, 0, 0, 0)
            p_lay.setSpacing(5)
            for text in quick_pills[:4]:
                short = text.split("(")[0].strip()
                lbl = QLabel(short)
                lbl.setAlignment(Qt.AlignmentFlag.AlignCenter)
                lbl.setStyleSheet(
                    """
                    background: rgba(10, 132, 255, 36);
                    border: 1px solid rgba(10, 132, 255, 76);
                    border-radius: 7px;
                    padding: 4px 6px;
                    font-size: 11px;
                    font-weight: 600;
                    color: #BFDBFE;
                    """
                )
                p_lay.addWidget(lbl)
            self._body_lay.insertWidget(self._body_lay.count() - 1, pill_bar)

        self._add_card(
            "基本属性",
            [
                ("文件名", meta.file_name),
                ("尺寸", meta.dimensions),
                ("像素", meta.megapixels),
                ("格式", meta.format_name),
                ("文件大小", meta.file_size_str),
                ("色彩模式", meta.color_mode),
                ("修改时间", meta.modified_time),
            ],
        )

        if meta.has_exif():
            camera = " ".join(x for x in (meta.camera_make, meta.camera_model) if x and x not in meta.camera_model) or meta.camera_model
            self._add_card(
                "拍摄参数 (EXIF)",
                [
                    ("相机", camera),
                    ("镜头", meta.lens_model),
                    ("拍摄时间", meta.date_taken),
                    ("焦距", meta.focal_length),
                    ("光圈", meta.aperture),
                    ("快门", meta.shutter_speed),
                    ("感光度", meta.iso),
                    ("曝光补偿", meta.exposure_bias),
                    ("测光模式", meta.metering_mode),
                    ("白平衡", meta.white_balance),
                    ("闪光灯", meta.flash),
                    ("色彩空间", meta.color_space),
                    ("软件", meta.software),
                    ("GPS 坐标", meta.gps_coords),
                ],
            )
        else:
            self._add_card("拍摄参数 (EXIF)", [("状态", "此图片不包含 EXIF 拍摄信息")])

        if meta.file_path:
            self._add_card("文件路径", [("位置", meta.file_path)])
        self.btn_reveal.setEnabled(bool(meta.file_path))
        self.btn_copy_path.setEnabled(bool(meta.file_path))
        self._body.updateGeometry()
        self._body.adjustSize()
