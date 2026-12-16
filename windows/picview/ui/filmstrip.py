"""Smooth horizontal thumbnail filmstrip bar with async loading and active highlight."""

from __future__ import annotations

import os

from PySide6.QtCore import QPoint, QSize, Qt, Signal
from PySide6.QtGui import QColor, QIcon, QPainter, QPixmap, QWheelEvent
from PySide6.QtWidgets import QHBoxLayout, QListWidget, QListWidgetItem, QWidget

from ..core.image_loader import ImageCacheManager
from .theme import make_glass_panel_style


class _FilmstripList(QListWidget):
    """Horizontal list that translates vertical wheel scrolling into smooth horizontal scrolling."""

    def wheelEvent(self, event: QWheelEvent) -> None:
        delta = event.angleDelta().y() or event.angleDelta().x()
        bar = self.horizontalScrollBar()
        bar.setValue(bar.value() - int(delta * 0.8))
        event.accept()


class FilmstripBar(QWidget):
    """Bottom collapsible frosted-glass thumbnail filmstrip."""

    index_selected = Signal(int)
    thumb_context_requested = Signal(str, QPoint)

    THUMB_SIZE = 68

    def __init__(self, cache: ImageCacheManager, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._cache = cache
        self._paths: list[str] = []
        self._path_to_row: dict[str, int] = {}
        self._placeholder = self._make_placeholder()

        self.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        self.setFixedHeight(92)
        self.setObjectName("FilmstripBar")
        self.setStyleSheet(f"QWidget#FilmstripBar {{ {make_glass_panel_style(radius=14, alpha=220)} }}")

        lay = QHBoxLayout(self)
        lay.setContentsMargins(8, 6, 8, 6)

        self.list_widget = _FilmstripList()
        self.list_widget.setFlow(QListWidget.Flow.LeftToRight)
        self.list_widget.setWrapping(False)
        self.list_widget.setViewMode(QListWidget.ViewMode.IconMode)
        self.list_widget.setResizeMode(QListWidget.ResizeMode.Adjust)
        self.list_widget.setMovement(QListWidget.Movement.Static)
        self.list_widget.setIconSize(QSize(self.THUMB_SIZE, self.THUMB_SIZE))
        self.list_widget.setGridSize(QSize(self.THUMB_SIZE + 12, self.THUMB_SIZE + 10))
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
        lay.addWidget(self.list_widget)

        self._cache.thumbnail_ready.connect(self._on_thumb_ready)
        self._suppress_signal = False

    def _make_placeholder(self) -> QIcon:
        pm = QPixmap(self.THUMB_SIZE, self.THUMB_SIZE)
        pm.fill(QColor(36, 39, 48))
        return QIcon(pm)

    def _format_square_thumb(self, pix: QPixmap) -> QIcon:
        out = QPixmap(self.THUMB_SIZE, self.THUMB_SIZE)
        out.fill(Qt.GlobalColor.transparent)
        scaled = pix.scaled(
            self.THUMB_SIZE,
            self.THUMB_SIZE,
            Qt.AspectRatioMode.KeepAspectRatio,
            Qt.TransformationMode.SmoothTransformation,
        )
        p = QPainter(out)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        x = (self.THUMB_SIZE - scaled.width()) // 2
        y = (self.THUMB_SIZE - scaled.height()) // 2
        p.drawPixmap(x, y, scaled)
        p.end()
        return QIcon(out)

    def set_images(self, paths: list[str], current_index: int = 0) -> None:
        self._suppress_signal = True
        self.list_widget.clear()
        self._paths = list(paths)
        self._path_to_row.clear()

        for i, path in enumerate(self._paths):
            norm = os.path.normpath(path)
            self._path_to_row[norm] = i
            item = QListWidgetItem(self._placeholder, "")
            item.setToolTip(os.path.basename(path))
            item.setSizeHint(QSize(self.THUMB_SIZE + 8, self.THUMB_SIZE + 8))
            self.list_widget.addItem(item)

        if 0 <= current_index < len(self._paths):
            self.list_widget.setCurrentRow(current_index)
            self.list_widget.scrollToItem(
                self.list_widget.item(current_index),
                QListWidget.ScrollHint.PositionAtCenter,
            )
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
        # Request around visible viewport & current index
        vp = self.list_widget.viewport()
        left_item = self.list_widget.itemAt(4, vp.height() // 2)
        right_item = self.list_widget.itemAt(max(4, vp.width() - 4), vp.height() // 2)
        start = self.list_widget.row(left_item) if left_item else max(0, cur - 10)
        end = self.list_widget.row(right_item) if right_item else min(len(self._paths) - 1, cur + 10)
        start = max(0, start - 6)
        end = min(len(self._paths) - 1, end + 6)

        for idx in range(start, end + 1):
            p = self._paths[idx]
            pix = self._cache.request_thumbnail(p, size=140)
            if pix is not None:
                item = self.list_widget.item(idx)
                if item:
                    item.setIcon(self._format_square_thumb(pix))

    def _on_thumb_ready(self, path: str, pix: QPixmap) -> None:
        row = self._path_to_row.get(os.path.normpath(path))
        if row is not None and 0 <= row < self.list_widget.count():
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

    def showEvent(self, event) -> None:
        super().showEvent(event)
        self._request_visible_thumbs()
