"""Collapsible frosted-glass right sidebar displaying scrollable RGB Histogram, video & EXIF metadata."""

from __future__ import annotations

from PySide6.QtCore import QPointF, QRectF, Qt, Signal
from PySide6.QtGui import QColor, QLinearGradient, QMouseEvent, QPainter, QPainterPath, QPen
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
from .theme import get_icon, paint_frosted_panel


class _InfoWidthGrip(QWidget):
    """Left-edge 6px vertical handle to resize InfoPanel width by dragging."""

    drag_delta_x = Signal(int)
    drag_finished = Signal()
    double_clicked = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setFixedWidth(6)
        self.setCursor(Qt.CursorShape.SizeHorCursor)
        self.setToolTip("左右拖动调节信息栏宽度，双击恢复默认")
        self._dragging = False
        self._last_x = 0

    def paintEvent(self, event) -> None:
        if not (self.underMouse() or self._dragging):
            return
        p = QPainter(self)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor(10, 132, 255, 160))
        p.drawRect(0, 0, 2, self.height())

    def enterEvent(self, event) -> None:
        self.update()
        super().enterEvent(event)

    def leaveEvent(self, event) -> None:
        self.update()
        super().leaveEvent(event)

    def mousePressEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self._dragging = True
            self._last_x = int(round(event.globalPosition().x()))
            self.update()
            event.accept()

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        if self._dragging:
            cur_x = int(round(event.globalPosition().x()))
            dx = cur_x - self._last_x
            if dx != 0:
                self._last_x = cur_x
                self.drag_delta_x.emit(dx)
            event.accept()

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton and self._dragging:
            self._dragging = False
            self.update()
            self.drag_finished.emit()
            event.accept()

    def mouseDoubleClickEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self._dragging = False
            self.double_clicked.emit()
            event.accept()


class HistogramWidget(QWidget):
    """Compact smooth anti-aliased RGB + Luminance histogram curve."""

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setFixedHeight(84)
        self.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
        self._data: HistogramData | None = None

    def set_data(self, data: HistogramData | None) -> None:
        self._data = data
        self.update()

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)

        rect = QRectF(self.rect()).adjusted(0.5, 0.5, -0.5, -0.5)
        bg_path = QPainterPath()
        bg_path.addRoundedRect(rect, 9.0, 9.0)
        p.fillPath(bg_path, QColor(12, 14, 19, 210))
        p.setPen(QPen(QColor(255, 255, 255, 26), 1.0))
        p.drawPath(bg_path)

        p.setPen(QPen(QColor(255, 255, 255, 16), 1.0))
        for frac in (0.25, 0.5, 0.75):
            gx = rect.left() + rect.width() * frac
            p.drawLine(QPointF(gx, rect.top() + 6.0), QPointF(gx, rect.bottom() - 6.0))

        if self._data is None:
            p.setPen(QColor(148, 163, 184, 150))
            p.drawText(rect, Qt.AlignmentFlag.AlignCenter, "无直方图数据")
            return

        pad_x = 8.0
        pad_y = 6.0
        w = max(10.0, rect.width() - pad_x * 2)
        h = max(10.0, rect.height() - pad_y * 2)
        base_y = rect.bottom() - pad_y

        channels = [
            (self._data.luma, QColor(226, 232, 240, 55), QColor(226, 232, 240, 140)),
            (self._data.red, QColor(248, 113, 113, 72), QColor(248, 113, 113, 215)),
            (self._data.green, QColor(74, 222, 128, 72), QColor(74, 222, 128, 215)),
            (self._data.blue, QColor(96, 165, 250, 72), QColor(96, 165, 250, 215)),
        ]

        p.setClipPath(bg_path)
        for arr, fill_col, stroke_col in channels:
            path = QPainterPath()
            path.moveTo(rect.left() + pad_x, base_y)
            for i in range(256):
                x = rect.left() + pad_x + (i / 255.0) * w
                y = base_y - float(arr[i]) * h
                path.lineTo(x, y)
            path.lineTo(rect.left() + pad_x + w, base_y)
            path.closeSubpath()

            grad = QLinearGradient(0.0, rect.top() + pad_y, 0.0, base_y)
            grad.setColorAt(0.0, fill_col)
            c_bot = QColor(fill_col)
            c_bot.setAlpha(12)
            grad.setColorAt(1.0, c_bot)
            p.fillPath(path, grad)
            pen = QPen(stroke_col, 1.15)
            pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
            pen.setCapStyle(Qt.PenCapStyle.RoundCap)
            p.setPen(pen)
            p.drawPath(path)


class InfoPanel(QWidget):
    """Right-hand responsive frosted EXIF, media & file inspector sidebar."""

    close_requested = Signal()
    reveal_requested = Signal()
    copy_path_requested = Signal()
    width_changed = Signal(int)
    width_committed = Signal(int)
    histogram_toggled = Signal(bool)

    DEFAULT_WIDTH = 290
    MIN_WIDTH = 200
    MAX_WIDTH = 420

    def __init__(
        self,
        preferred_width: int = 290,
        histogram_expanded: bool = True,
        parent: QWidget | None = None,
    ) -> None:
        super().__init__(parent)
        self._preferred_width = max(self.MIN_WIDTH, min(self.MAX_WIDTH, int(preferred_width)))
        self._hist_expanded = bool(histogram_expanded)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setMinimumWidth(self.MIN_WIDTH)
        self.setObjectName("InfoPanel")
        self.setStyleSheet("QWidget#InfoPanel { background: transparent; border: none; }")

        outer = QHBoxLayout(self)
        outer.setContentsMargins(0, 0, 0, 0)
        outer.setSpacing(0)

        self._grip = _InfoWidthGrip(self)
        self._grip.drag_delta_x.connect(lambda dx: self.set_preferred_width(self._preferred_width - dx, commit=False))
        self._grip.drag_finished.connect(lambda: self.width_committed.emit(self._preferred_width))
        self._grip.double_clicked.connect(lambda: self.set_preferred_width(self.DEFAULT_WIDTH, commit=True))
        outer.addWidget(self._grip)

        root_host = QWidget(self)
        root_host.setStyleSheet("background: transparent;")
        root = QVBoxLayout(root_host)
        root.setContentsMargins(8, 10, 12, 10)
        root.setSpacing(8)
        outer.addWidget(root_host, 1)

        # Header
        top = QHBoxLayout()
        self._lbl_hdr = QLabel("图片信息与 EXIF")
        self._lbl_hdr.setStyleSheet("font-size: 13px; font-weight: 600; color: #F8FAFC; background: transparent;")
        top.addWidget(self._lbl_hdr)
        top.addStretch(1)

        btn_x = QPushButton()
        btn_x.setIcon(get_icon("close", "#CBD5E1", 14))
        btn_x.setFixedSize(26, 26)
        btn_x.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_x.setStyleSheet("QPushButton { background: transparent; border: none; border-radius: 6px; } QPushButton:hover { background: rgba(255,255,255,24); }")
        btn_x.clicked.connect(self.close_requested.emit)
        top.addWidget(btn_x)
        root.addLayout(top)

        # Scrollable cards (Histogram sits neatly inside so info cards are always reachable)
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        scroll.setStyleSheet("background: transparent;")

        self._body = QWidget()
        self._body.setStyleSheet("background: transparent;")
        self._body.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
        self._body_lay = QVBoxLayout(self._body)
        self._body_lay.setContentsMargins(0, 2, 2, 6)
        self._body_lay.setSpacing(8)

        # Collapsible RGB Histogram card inside scroll area
        self._hist_card = QWidget()
        self._hist_card.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        self._hist_card.setObjectName("MetaCard")
        self._hist_card.setStyleSheet(
            "QWidget#MetaCard { background: rgba(255, 255, 255, 11); border: 1px solid rgba(255, 255, 255, 18); border-radius: 10px; }"
        )
        h_lay = QVBoxLayout(self._hist_card)
        h_lay.setContentsMargins(9, 7, 9, 8)
        h_lay.setSpacing(6)

        self._btn_hist_toggle = QPushButton()
        self._btn_hist_toggle.setCursor(Qt.CursorShape.PointingHandCursor)
        self._btn_hist_toggle.setStyleSheet(
            "QPushButton { background: transparent; border: none; color: #60A5FA; font-size: 11px; font-weight: 600; text-align: left; padding: 0; }"
        )
        self._btn_hist_toggle.clicked.connect(self._toggle_hist)
        h_lay.addWidget(self._btn_hist_toggle)

        self.histogram = HistogramWidget()
        h_lay.addWidget(self.histogram)
        self._body_lay.addWidget(self._hist_card)
        self._body_lay.addStretch(1)

        scroll.setWidget(self._body)
        root.addWidget(scroll, 1)
        self.set_histogram_expanded(self._hist_expanded, emit=False)

        # Quick action buttons at bottom
        act_row = QHBoxLayout()
        act_row.setSpacing(6)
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

    def preferred_width(self) -> int:
        return self._preferred_width

    def set_preferred_width(self, width: int, commit: bool = False) -> None:
        clamped = max(self.MIN_WIDTH, min(self.MAX_WIDTH, int(width)))
        if clamped != self._preferred_width:
            self._preferred_width = clamped
            self.width_changed.emit(clamped)
        if commit:
            self.width_committed.emit(clamped)

    def set_histogram_expanded(self, expanded: bool, emit: bool = False) -> None:
        self._hist_expanded = bool(expanded)
        self.histogram.setVisible(self._hist_expanded)
        arrow = "▾" if self._hist_expanded else "▸"
        self._btn_hist_toggle.setText(f"{arrow} RGB 直方图（点击折叠/展开）")
        if emit:
            self.histogram_toggled.emit(self._hist_expanded)

    def _toggle_hist(self) -> None:
        self.set_histogram_expanded(not self._hist_expanded, emit=True)

    @staticmethod
    def _btn_qss() -> str:
        return """
        QPushButton {
            background: rgba(255, 255, 255, 16);
            border: 1px solid rgba(255, 255, 255, 22);
            border-radius: 8px;
            padding: 6px 8px;
            color: #E2E8F0;
            font-size: 12px;
        }
        QPushButton:hover { background: rgba(255, 255, 255, 28); }
        """

    def _clear_cards(self) -> None:
        # Preserve index 0 (_hist_card) and last item (stretch)
        while self._body_lay.count() > 2:
            item = self._body_lay.takeAt(1)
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
        card.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Maximum)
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
        c_lay.setContentsMargins(10, 8, 10, 8)
        c_lay.setSpacing(5)

        hdr = QLabel(title)
        hdr.setStyleSheet("font-size: 11px; font-weight: 600; color: #60A5FA; border: none; background: transparent;")
        c_lay.addWidget(hdr)

        for label, value in valid:
            row = QHBoxLayout()
            row.setSpacing(6)
            lk = QLabel(label)
            lk.setStyleSheet("font-size: 11px; color: rgba(203, 213, 225, 155); border: none; background: transparent;")
            lk.setFixedWidth(64)
            disp = (
                value.replace("\\", "\\\u200b").replace("/", "/\u200b")
                if (label == "位置" or (len(value) > 28 and ("\\" in value or "/" in value)))
                else value
            )
            lv = QLabel(disp)
            lv.setToolTip(value)
            lv.setWordWrap(True)
            lv.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
            lv.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
            lv.setStyleSheet("font-size: 11px; color: #F1F5F9; border: none; background: transparent;")
            row.addWidget(lk, 0, Qt.AlignmentFlag.AlignTop)
            row.addWidget(lv, 1)
            c_lay.addLayout(row)

        self._body_lay.insertWidget(self._body_lay.count() - 1, card)
        card.show()

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        paint_frosted_panel(self, p, radius=0.0, tint=QColor(11, 12, 16, 196), border_alpha=28, edge_mode="left")

    def show_empty_state(self) -> None:
        self._lbl_hdr.setText("媒体信息与 EXIF")
        self.histogram.set_data(None)
        self._hist_card.setVisible(False)
        self._clear_cards()
        self._add_card(
            "提示",
            [("状态", "打开图片或视频后，将自动读取 RGB 直方图与 EXIF 信息")],
        )
        self.btn_reveal.setEnabled(False)
        self.btn_copy_path.setEnabled(False)
        self._body.adjustSize()
        self._body.updateGeometry()
        self.update()

    def update_metadata(
        self,
        meta: ImageMetadata,
        hist: HistogramData | None,
        media_extra: list[tuple[str, str]] | None = None,
        is_video: bool = False,
        is_live: bool = False,
    ) -> None:
        if is_video:
            self._lbl_hdr.setText("视频信息")
        elif is_live:
            self._lbl_hdr.setText("实况照片信息")
        else:
            self._lbl_hdr.setText("图片信息与 EXIF")
        self.histogram.set_data(hist)
        self._hist_card.setVisible(hist is not None)
        self.histogram.setVisible(hist is not None and self._hist_expanded)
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
                    padding: 4px 5px;
                    font-size: 11px;
                    font-weight: 600;
                    color: #BFDBFE;
                    """
                )
                p_lay.addWidget(lbl)
            self._body_lay.insertWidget(self._body_lay.count() - 1, pill_bar)

        if media_extra:
            self._add_card("视频 / 实况参数", media_extra)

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
        elif not media_extra:
            self._add_card("拍摄参数 (EXIF)", [("状态", "此文件不包含 EXIF 拍摄信息")])

        if meta.file_path:
            self._add_card("文件路径", [("位置", meta.file_path)])
        self.btn_reveal.setEnabled(bool(meta.file_path))
        self.btn_copy_path.setEnabled(bool(meta.file_path))
        self._body.adjustSize()
        self._body.updateGeometry()
        self.update()
