"""Smooth horizontal thumbnail filmstrip bar with draggable resize handle and active highlight."""

from __future__ import annotations

import os

from PySide6.QtCore import QPoint, QRectF, QSize, Qt, Signal
from PySide6.QtGui import QBrush, QColor, QMouseEvent, QPainter, QPainterPath, QPen, QPixmap, QTransform, QWheelEvent
from PySide6.QtWidgets import QAbstractItemView, QListWidget, QListWidgetItem, QStyledItemDelegate, QVBoxLayout, QWidget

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
    """Horizontal list supporting hover glow, click without auto-scroll drift, and Ctrl+Wheel resize."""

    ctrl_wheel_step = Signal(int)
    row_clicked = Signal(int)

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._hover_row: int = -1
        self.setMouseTracking(True)
        self.viewport().setMouseTracking(True)
        self.setAutoScroll(False)
        self.setHorizontalScrollMode(QAbstractItemView.ScrollMode.ScrollPerPixel)

    def hover_row(self) -> int:
        return self._hover_row

    def _update_hover_at(self, pos: QPoint) -> None:
        idx = self.indexAt(pos)
        new_row = idx.row() if idx.isValid() else -1
        if new_row == self._hover_row:
            return
        old_row = self._hover_row
        self._hover_row = new_row
        vp = self.viewport()
        for r in (old_row, new_row):
            if 0 <= r < self.count():
                item_idx = self.model().index(r, 0)
                rect = self.visualRect(item_idx)
                if not rect.isEmpty():
                    vp.update(rect.adjusted(-4, -4, 4, 4))

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        self._update_hover_at(event.position().toPoint())
        event.accept()

    def leaveEvent(self, event) -> None:
        if self._hover_row != -1:
            old_row = self._hover_row
            self._hover_row = -1
            if 0 <= old_row < self.count():
                rect = self.visualRect(self.model().index(old_row, 0))
                if not rect.isEmpty():
                    self.viewport().update(rect.adjusted(-4, -4, 4, 4))
        super().leaveEvent(event)

    def mousePressEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            idx = self.indexAt(event.position().toPoint())
            if idx.isValid():
                bar = self.horizontalScrollBar()
                old_val = bar.value()
                self.row_clicked.emit(idx.row())
                if bar.value() != old_val:
                    bar.setValue(old_val)
            event.accept()
            return
        if event.button() == Qt.MouseButton.RightButton:
            event.accept()
            return
        super().mousePressEvent(event)

    def mouseDoubleClickEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            idx = self.indexAt(event.position().toPoint())
            if idx.isValid():
                bar = self.horizontalScrollBar()
                old_val = bar.value()
                self.row_clicked.emit(idx.row())
                if bar.value() != old_val:
                    bar.setValue(old_val)
            event.accept()
            return
        super().mouseDoubleClickEvent(event)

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
        self._update_hover_at(event.position().toPoint())
        event.accept()


class _FilmstripItemDelegate(QStyledItemDelegate):
    """Paints anti-aliased rounded thumbnails with pure-line glowing borders (no QSS corner artifacts)."""

    def __init__(self, bar: "FilmstripBar") -> None:
        super().__init__(bar.list_widget)
        self._bar = bar
        self._scaled_cache: dict[tuple[int, int, int], QPixmap] = {}

    def clear_cache(self) -> None:
        self._scaled_cache.clear()

    def invalidate_row(self, row: int) -> None:
        stale = [k for k in self._scaled_cache if k[0] == row]
        for k in stale:
            del self._scaled_cache[k]

    def paint(self, painter: QPainter, option, index) -> None:
        row = index.row()
        s = float(self._bar._thumb_size)
        rect = QRectF(option.rect)
        card = QRectF(rect.center().x() - s * 0.5, rect.center().y() - s * 0.5, s, s)
        raw = self._bar._raw_thumbs.get(row)
        has_img = raw is not None and not raw.isNull()

        painter.save()
        painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)

        card_path = QPainterPath()
        card_path.addRoundedRect(card, 7.0, 7.0)
        painter.fillPath(card_path, QColor(255, 255, 255, 10) if has_img else QColor(24, 26, 34, 210))

        if has_img and raw is not None:
            inner = card.adjusted(2.0, 2.0, -2.0, -2.0)
            dpr = max(1.0, float(self._bar.devicePixelRatioF()))
            key = (row, int(self._bar._thumb_size), int(round(dpr * 100)))
            scaled_pm = self._scaled_cache.get(key)
            if scaled_pm is None or scaled_pm.isNull():
                px_w = max(1, int(round(inner.width() * dpr)))
                px_h = max(1, int(round(inner.height() * dpr)))
                scaled_pm = raw.scaled(
                    px_w,
                    px_h,
                    Qt.AspectRatioMode.KeepAspectRatio,
                    Qt.TransformationMode.SmoothTransformation,
                )
                scaled_pm.setDevicePixelRatio(1.0)
                if len(self._scaled_cache) > 256:
                    self._scaled_cache.clear()
                self._scaled_cache[key] = scaled_pm
            draw_w = scaled_pm.width() / dpr
            draw_h = scaled_pm.height() / dpr
            draw_rect = QRectF(
                inner.center().x() - draw_w * 0.5,
                inner.center().y() - draw_h * 0.5,
                draw_w,
                draw_h,
            )
            img_path = QPainterPath()
            img_path.addRoundedRect(draw_rect, 5.5, 5.5)
            brush = QBrush(scaled_pm)
            tr = QTransform()
            tr.translate(draw_rect.left(), draw_rect.top())
            tr.scale(
                draw_rect.width() / max(1.0, float(scaled_pm.width())),
                draw_rect.height() / max(1.0, float(scaled_pm.height())),
            )
            brush.setTransform(tr)
            painter.fillPath(img_path, brush)

        # Draw pure continuous rounded-rect line border + outer glow on top so icons never clip edges.
        selected = row == self._bar.list_widget.currentRow()
        hovered = row == self._bar.list_widget.hover_row()
        border_path = QPainterPath()
        border_path.addRoundedRect(card.adjusted(0.75, 0.75, -0.75, -0.75), 7.0, 7.0)
        painter.setBrush(Qt.BrushStyle.NoBrush)

        if selected:
            for glow_w, glow_col in (
                (7.5, QColor(10, 132, 255, 28)),
                (4.8, QColor(10, 132, 255, 58)),
                (2.8, QColor(56, 189, 248, 96 if hovered else 76)),
            ):
                painter.setPen(QPen(glow_col, glow_w, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap, Qt.PenJoinStyle.RoundJoin))
                painter.drawPath(border_path)
            line_col = QColor("#38BDF8" if hovered else "#0A84FF")
            painter.setPen(QPen(line_col, 1.75, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap, Qt.PenJoinStyle.RoundJoin))
            painter.drawPath(border_path)
        elif hovered:
            for glow_w, glow_col in (
                (7.0, QColor(226, 240, 255, 22)),
                (4.5, QColor(226, 240, 255, 44)),
                (2.6, QColor(255, 255, 255, 76)),
            ):
                painter.setPen(QPen(glow_col, glow_w, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap, Qt.PenJoinStyle.RoundJoin))
                painter.drawPath(border_path)
            painter.setPen(QPen(QColor(255, 255, 255, 225), 1.5, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap, Qt.PenJoinStyle.RoundJoin))
            painter.drawPath(border_path)
        else:
            painter.setPen(QPen(QColor(255, 255, 255, 24), 1.0, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap, Qt.PenJoinStyle.RoundJoin))
            painter.drawPath(border_path)

        painter.restore()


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

        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setFixedHeight(self._thumb_size + 38)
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
        self.list_widget.setSpacing(0)
        self.list_widget.setIconSize(QSize(self._thumb_size, self._thumb_size))
        self.list_widget.setGridSize(QSize(self._thumb_size + 16, self._thumb_size + 16))
        self.list_widget.setVerticalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self.list_widget.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAsNeeded)
        self.list_widget.setUniformItemSizes(True)
        self.list_widget.setStyleSheet("QListWidget { background: transparent; border: none; outline: none; }")
        self._delegate = _FilmstripItemDelegate(self)
        self.list_widget.setItemDelegate(self._delegate)
        self.list_widget.row_clicked.connect(self._on_row_clicked)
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
        self._delegate.clear_cache()
        self.setFixedHeight(clamped + 38)
        self.list_widget.setIconSize(QSize(clamped, clamped))
        self.list_widget.setGridSize(QSize(clamped + 16, clamped + 16))
        hint = QSize(clamped + 14, clamped + 14)
        for row in range(self.list_widget.count()):
            item = self.list_widget.item(row)
            if item is not None:
                item.setSizeHint(hint)
        self.list_widget.viewport().update()
        cur = self.list_widget.currentRow()
        if 0 <= cur < self.list_widget.count():
            self.list_widget.scrollToItem(self.list_widget.item(cur), QListWidget.ScrollHint.EnsureVisible)
        self.size_changed.emit(clamped)
        if commit:
            self.size_committed.emit(clamped)

    def set_images(self, paths: list[str], current_index: int = 0) -> None:
        self._suppress_signal = True
        self._paths = list(paths)
        self._path_to_row.clear()
        self._raw_thumbs.clear()
        self._delegate.clear_cache()

        hint = QSize(self._thumb_size + 14, self._thumb_size + 14)
        self.list_widget.setUpdatesEnabled(False)
        try:
            self.list_widget.clear()
            for i, path in enumerate(self._paths):
                norm = os.path.normpath(path)
                self._path_to_row[os.path.normcase(norm)] = i
                item = QListWidgetItem("")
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

    def set_current_index(self, index: int, scroll: bool = True) -> None:
        if 0 <= index < self.list_widget.count():
            bar = self.list_widget.horizontalScrollBar()
            old_val = bar.value()
            self._suppress_signal = True
            self.list_widget.setCurrentRow(index)
            if scroll:
                self.list_widget.scrollToItem(
                    self.list_widget.item(index),
                    QListWidget.ScrollHint.PositionAtCenter,
                )
            elif bar.value() != old_val:
                bar.setValue(old_val)
            self._suppress_signal = False
            self.list_widget.viewport().update()
            self._request_visible_thumbs()

    def _request_visible_thumbs(self) -> None:
        if not self.isVisible() or not self._paths:
            return
        cur = max(0, self.list_widget.currentRow())
        vp = self.list_widget.viewport()
        vis_count = max(10, (max(200, vp.width()) // max(36, self._thumb_size + 16)) + 2)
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
                self._delegate.invalidate_row(idx)
                rect = self.list_widget.visualRect(self.list_widget.model().index(idx, 0))
                if not rect.isEmpty():
                    vp.update(rect.adjusted(-4, -4, 4, 4))

    def _on_thumb_ready(self, path: str, pix: QPixmap) -> None:
        row = self._path_to_row.get(os.path.normcase(os.path.normpath(path)))
        if row is not None and 0 <= row < self.list_widget.count():
            self._raw_thumbs[row] = pix
            self._delegate.invalidate_row(row)
            rect = self.list_widget.visualRect(self.list_widget.model().index(row, 0))
            if not rect.isEmpty():
                self.list_widget.viewport().update(rect.adjusted(-4, -4, 4, 4))

    def _on_row_clicked(self, row: int) -> None:
        if row < 0 or row >= self.list_widget.count():
            return
        bar = self.list_widget.horizontalScrollBar()
        old_val = bar.value()
        self._suppress_signal = True
        self.list_widget.setCurrentRow(row)
        if bar.value() != old_val:
            bar.setValue(old_val)
        self._suppress_signal = False
        self.list_widget.viewport().update()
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
