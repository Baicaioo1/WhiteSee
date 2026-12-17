"""Smooth horizontal thumbnail filmstrip bar with draggable resize handle and active highlight."""

from __future__ import annotations

import os

from PySide6.QtCore import QPoint, QRectF, QSize, Qt, Signal
from PySide6.QtGui import QColor, QIcon, QMouseEvent, QPainter, QPainterPath, QPixmap, QWheelEvent
from PySide6.QtWidgets import QListWidget, QListWidgetItem, QVBoxLayout, QWidget

from ..core.image_loader import ImageCacheManager
from .theme import paint_frosted_panel


class _FilmstripResizeGrip(QWidget):
    """Top 8px draggable grip for dynamically resizing filmstrip thumbnail width/height."""

    drag_delta_y = Signal(int)
    drag_finished = Signal()
    double_clicked = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setFixedHeight(8)
        self.setCursor(Qt.CursorShape.SizeVerCursor)
        self.setToolTip("上下拖动可自由调节缩略图宽度/大小，双击恢复默认 (Ctrl+滚轮亦可缩放)")
        self._dragging = False
        self._last_y = 0

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        w = min(44, max(24, self.width() // 16))
        x = (self.width() - w) * 0.5
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor(255, 255, 255, 84 if self.underMouse() or self._dragging else 46))
        p.drawRoundedRect(QRectF(x, 2.5, float(w), 3.0), 1.5, 1.5)

    def enterEvent(self, event) -> None:
        self.update()
        super().enterEvent(event)

    def leaveEvent(self, event) -> None:
        self.update()
        super().leaveEvent(event)

    def mousePressEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self._dragging = True
            self._last_y = int(round(event.globalPosition().y()))
            self.update()
            event.accept()

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        if self._dragging:
            cur_y = int(round(event.globalPosition().y()))
            dy = cur_y - self._last_y
            if dy != 0:
                self._last_y = cur_y
                self.drag_delta_y.emit(dy)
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


class _FilmstripList(QListWidget):
    """Horizontal list supporting vertical wheel scrolling and Ctrl+Wheel thumbnail resizing."""

    ctrl_wheel_step = Signal(int)

    def wheelEvent(self, event: QWheelEvent) -> None:
        delta = event.angleDelta().y() or event.angleDelta().x()
        if delta == 0:
            return
        if event.modifiers() & Qt.KeyboardModifier.ControlModifier:
            self.ctrl_wheel_step.emit(8 if delta > 0 else -8)
            event.accept()
            return
        bar = self.horizontalScrollBar()
        bar.setValue(bar.value() - int(delta * 0.8))
        event.accept()


class FilmstripBar(QWidget):
    """Bottom docked/collapsible frosted-glass thumbnail filmstrip with adjustable thumb size."""

    index_selected = Signal(int)
    thumb_context_requested = Signal(str, QPoint)
    size_changed = Signal(int)
    size_committed = Signal(int)

    DEFAULT_THUMB_SIZE = 68
    MIN_THUMB_SIZE = 44
    MAX_THUMB_SIZE = 160

    def __init__(self, cache: ImageCacheManager, thumb_size: int = 68, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._cache = cache
        self._thumb_size = max(self.MIN_THUMB_SIZE, min(self.MAX_THUMB_SIZE, int(thumb_size)))
        self._paths: list[str] = []
        self._path_to_row: dict[str, int] = {}
        self._raw_thumbs: dict[int, QPixmap] = {}
        self._placeholder = self._make_placeholder()

        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setFixedHeight(self._thumb_size + 34)
        self.setObjectName("FilmstripBar")
        self.setStyleSheet("QWidget#FilmstripBar { background: transparent; border: none; }")

        lay = QVBoxLayout(self)
        lay.setContentsMargins(8, 2, 8, 5)
        lay.setSpacing(2)

        self._grip = _FilmstripResizeGrip(self)
        self._grip.drag_delta_y.connect(lambda dy: self.set_thumb_size(self._thumb_size - dy, commit=False))
        self._grip.drag_finished.connect(lambda: self.size_committed.emit(self._thumb_size))
        self._grip.double_clicked.connect(lambda: self.set_thumb_size(self.DEFAULT_THUMB_SIZE, commit=True))
        lay.addWidget(self._grip)

        self.list_widget = _FilmstripList()
        self.list_widget.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.list_widget.setFlow(QListWidget.Flow.LeftToRight)
        self.list_widget.setWrapping(False)
        self.list_widget.setViewMode(QListWidget.ViewMode.IconMode)
        self.list_widget.setResizeMode(QListWidget.ResizeMode.Adjust)
        self.list_widget.setMovement(QListWidget.Movement.Static)
        self.list_widget.setIconSize(QSize(self._thumb_size, self._thumb_size))
        self.list_widget.setGridSize(QSize(self._thumb_size + 12, self._thumb_size + 10))
        self.list_widget.setVerticalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.list_widget.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAsNeeded)
        self.list_widget.setUniformItemSizes(True)
        self.list_widget.setStyleSheet(
            """
            QListWidget {
                background: transparent;
                border: none;
            }
            QListWidget::item {
                background: rgba(255, 255, 255, 10);
                border: 2px solid transparent;
                border-radius: 8px;
                padding: 2px;
                margin: 2px;
            }
            QListWidget::item:hover {
                border: 2px solid rgba(255, 255, 255, 75);
                background: rgba(255, 255, 255, 22);
            }
            QListWidget::item:selected {
                border: 2px solid #0A84FF;
                background: rgba(10, 132, 255, 50);
            }
            """
        )
        self.list_widget.currentRowChanged.connect(self._on_row_changed)
        self.list_widget.setContextMenuPolicy(Qt.ContextMenuPolicy.CustomContextMenu)
        self.list_widget.customContextMenuRequested.connect(self._on_context_menu)
        self.list_widget.horizontalScrollBar().valueChanged.connect(self._request_visible_thumbs)
        self.list_widget.ctrl_wheel_step.connect(
            lambda step: self.set_thumb_size(self._thumb_size + step, commit=True)
        )
        lay.addWidget(self.list_widget, 1)

        self._cache.thumbnail_ready.connect(self._on_thumb_ready)
        self._suppress_signal = False

    def thumb_size(self) -> int:
        return self._thumb_size

    def set_thumb_size(self, size: int, commit: bool = False) -> None:
        clamped = max(self.MIN_THUMB_SIZE, min(self.MAX_THUMB_SIZE, int(size)))
        if clamped == self._thumb_size:
            if commit:
                self.size_committed.emit(clamped)
            return
        self._thumb_size = clamped
        self._placeholder = self._make_placeholder()
        self.setFixedHeight(clamped + 34)
        self.list_widget.setIconSize(QSize(clamped, clamped))
        self.list_widget.setGridSize(QSize(clamped + 12, clamped + 10))
        hint = QSize(clamped + 8, clamped + 8)
        for row in range(self.list_widget.count()):
            item = self.list_widget.item(row)
            if item is None:
                continue
            item.setSizeHint(hint)
            raw = self._raw_thumbs.get(row)
            item.setIcon(self._format_square_thumb(raw) if raw is not None else self._placeholder)
        cur = self.list_widget.currentRow()
        if 0 <= cur < self.list_widget.count():
            self.list_widget.scrollToItem(self.list_widget.item(cur), QListWidget.ScrollHint.EnsureVisible)
        self.size_changed.emit(clamped)
        if commit:
            self.size_committed.emit(clamped)

    def _make_placeholder(self) -> QIcon:
        s = self._thumb_size
        dpr = max(1.0, self.devicePixelRatioF())
        px = max(s, int(round(s * dpr)))
        pm = QPixmap(px, px)
        pm.fill(Qt.GlobalColor.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        path = QPainterPath()
        r = 6.0 * dpr
        path.addRoundedRect(QRectF(0.0, 0.0, float(px), float(px)), r, r)
        p.fillPath(path, QColor(28, 30, 38, 210))
        p.end()
        pm.setDevicePixelRatio(dpr)
        return QIcon(pm)

    def _format_square_thumb(self, pix: QPixmap) -> QIcon:
        s = self._thumb_size
        dpr = max(1.0, self.devicePixelRatioF())
        px = max(s, int(round(s * dpr)))
        out = QPixmap(px, px)
        out.fill(Qt.GlobalColor.transparent)
        scaled = pix.scaled(
            px,
            px,
            Qt.AspectRatioMode.KeepAspectRatio,
            Qt.TransformationMode.SmoothTransformation,
        )
        scaled.setDevicePixelRatio(1.0)
        p = QPainter(out)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        dx = (px - scaled.width()) * 0.5
        dy = (px - scaled.height()) * 0.5
        clip = QPainterPath()
        r = 6.0 * dpr
        clip.addRoundedRect(QRectF(dx, dy, float(scaled.width()), float(scaled.height())), r, r)
        p.setClipPath(clip)
        p.drawPixmap(QRectF(dx, dy, float(scaled.width()), float(scaled.height())), scaled, QRectF(scaled.rect()))
        p.end()
        out.setDevicePixelRatio(dpr)
        return QIcon(out)

    def set_images(self, paths: list[str], current_index: int = 0) -> None:
        self._suppress_signal = True
        self._paths = list(paths)
        self._path_to_row.clear()
        self._raw_thumbs.clear()

        hint = QSize(self._thumb_size + 8, self._thumb_size + 8)
        self.list_widget.setUpdatesEnabled(False)
        try:
            self.list_widget.clear()
            for i, path in enumerate(self._paths):
                norm = os.path.normpath(path)
                self._path_to_row[os.path.normcase(norm)] = i
                item = QListWidgetItem(self._placeholder, "")
                item.setToolTip(os.path.basename(path))
                item.setSizeHint(hint)
                self.list_widget.addItem(item)

            if 0 <= current_index < len(self._paths):
                self.list_widget.setCurrentRow(current_index)
                self.list_widget.scrollToItem(
                    self.list_widget.item(current_index),
                    QListWidget.ScrollHint.PositionAtCenter,
                )
        finally:
            self.list_widget.setUpdatesEnabled(True)
        self._suppress_signal = False
        self._request_visible_thumbs()

    def set_current_index(self, index: int) -> None:
        if 0 <= index < self.list_widget.count():
            self._suppress_signal = True
            self.list_widget.setCurrentRow(index)
            self.list_widget.scrollToItem(
                self.list_widget.item(index),
                QListWidget.ScrollHint.PositionAtCenter,
            )
            self._suppress_signal = False
            self._request_visible_thumbs()

    def _request_visible_thumbs(self) -> None:
        if not self.isVisible() or not self._paths:
            return
        cur = max(0, self.list_widget.currentRow())
        vp = self.list_widget.viewport()
        vis_count = max(10, (max(200, vp.width()) // max(36, self._thumb_size + 12)) + 2)
        left_item = self.list_widget.itemAt(4, vp.height() // 2)
        right_item = self.list_widget.itemAt(max(4, vp.width() - 4), vp.height() // 2)
        start = self.list_widget.row(left_item) if left_item else max(0, cur - vis_count)
        end = self.list_widget.row(right_item) if right_item else min(len(self._paths) - 1, max(cur, start) + vis_count)
        start = max(0, start - 6)
        end = min(len(self._paths) - 1, end + 6)

        req_sz = 260 if int(round(self._thumb_size * max(1.0, self.devicePixelRatioF()))) > 160 else 180
        for idx in range(start, end + 1):
            if idx in self._raw_thumbs:
                continue
            p = self._paths[idx]
            pix = self._cache.request_thumbnail(p, size=req_sz)
            if pix is not None:
                self._raw_thumbs[idx] = pix
                item = self.list_widget.item(idx)
                if item:
                    item.setIcon(self._format_square_thumb(pix))

    def _on_thumb_ready(self, path: str, pix: QPixmap) -> None:
        row = self._path_to_row.get(os.path.normcase(os.path.normpath(path)))
        if row is not None and 0 <= row < self.list_widget.count():
            self._raw_thumbs[row] = pix
            item = self.list_widget.item(row)
            if item:
                item.setIcon(self._format_square_thumb(pix))

    def _on_row_changed(self, row: int) -> None:
        if not self._suppress_signal and row >= 0:
            self.index_selected.emit(row)

    def _on_context_menu(self, pos: QPoint) -> None:
        item = self.list_widget.itemAt(pos)
        if item is None:
            return
        row = self.list_widget.row(item)
        if 0 <= row < len(self._paths):
            self.thumb_context_requested.emit(self._paths[row], self.list_widget.viewport().mapToGlobal(pos))

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        paint_frosted_panel(self, p, radius=14.0, tint=QColor(11, 12, 16, 184), border_alpha=30)

    def resizeEvent(self, event) -> None:
        super().resizeEvent(event)
        self._request_visible_thumbs()

    def showEvent(self, event) -> None:
        super().showEvent(event)
        self._request_visible_thumbs()
