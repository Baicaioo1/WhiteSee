"""Responsive Grid Gallery view with search, sort, recursive scan toggle, and thumbnail sizing."""

from __future__ import annotations

import os
from collections import OrderedDict

from PySide6.QtCore import QPoint, QRectF, QSize, Qt, Signal
from PySide6.QtGui import QColor, QIcon, QPainter, QPainterPath, QPixmap
from PySide6.QtWidgets import (
    QCheckBox,
    QComboBox,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QListWidget,
    QListWidgetItem,
    QPushButton,
    QSlider,
    QVBoxLayout,
    QWidget,
)

from ..core.config import SortMode
from ..core.image_loader import ImageCacheManager
from .theme import get_icon


class GalleryView(QWidget):
    """Full-window grid gallery browser for current folder (and optional subfolders)."""

    image_activated = Signal(str)  # path
    close_gallery = Signal()
    sort_changed = Signal(str, bool)  # mode, descending
    recursive_changed = Signal(bool)
    thumb_size_changed = Signal(int)
    thumb_context_requested = Signal(str, QPoint)

    def __init__(self, cache: ImageCacheManager, thumb_size: int = 180, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._cache = cache
        self._all_paths: list[str] = []
        self._visible_paths: list[str] = []
        self._path_to_row: dict[str, int] = {}
        self._loaded_icon_rows: OrderedDict[int, None] = OrderedDict()
        self._placeholder_icon: QIcon | None = None
        self._thumb_size = max(110, min(320, thumb_size))
        self._descending = False

        self.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        self.setObjectName("GalleryView")
        self.setStyleSheet("QWidget#GalleryView { background-color: rgba(10, 11, 15, 224); }")

        root = QVBoxLayout(self)
        root.setContentsMargins(16, 54, 16, 16)
        root.setSpacing(12)

        # Header control bar
        hdr = QWidget()
        hdr.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        hdr.setObjectName("GalleryHeader")
        hdr.setStyleSheet(
            """
            QWidget#GalleryHeader {
                background-color: rgba(18, 19, 25, 222);
                border: 1px solid rgba(255, 255, 255, 26);
                border-radius: 12px;
            }
            """
        )
        h_lay = QHBoxLayout(hdr)
        h_lay.setContentsMargins(12, 8, 12, 8)
        h_lay.setSpacing(10)

        self.btn_back = QPushButton(" 返回看图")
        self.btn_back.setIcon(get_icon("prev", "#FFFFFF", 15))
        self.btn_back.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_back.setStyleSheet(
            """
            QPushButton {
                background: #0A84FF; color: #FFF; border: none; border-radius: 8px;
                padding: 6px 12px; font-size: 12px; font-weight: 500;
            }
            QPushButton:hover { background: #1E90FF; }
            """
        )
        self.btn_back.clicked.connect(self.close_gallery.emit)
        h_lay.addWidget(self.btn_back)

        self.lbl_count = QLabel("0 张图片")
        self.lbl_count.setStyleSheet("font-size: 12px; color: #94A3B8; border: none; background: transparent;")
        h_lay.addWidget(self.lbl_count)

        # Search box
        self.edit_search = QLineEdit()
        self.edit_search.setPlaceholderText("搜索文件名…")
        self.edit_search.setClearButtonEnabled(True)
        self.edit_search.setFixedWidth(210)
        self.edit_search.setStyleSheet(
            """
            QLineEdit {
                background: rgba(255, 255, 255, 14);
                border: 1px solid rgba(255, 255, 255, 22);
                border-radius: 8px;
                padding: 5px 10px;
                color: #F1F5F9;
                font-size: 12px;
            }
            QLineEdit:focus { border: 1px solid #0A84FF; }
            """
        )
        self.edit_search.textChanged.connect(self._apply_filter)
        h_lay.addWidget(self.edit_search)

        # Sort mode
        self.cmb_sort = QComboBox()
        self._sort_keys = list(SortMode.LABELS.keys())
        for k in self._sort_keys:
            self.cmb_sort.addItem(SortMode.LABELS[k], k)
        self.cmb_sort.setFixedWidth(145)
        self.cmb_sort.currentIndexChanged.connect(self._emit_sort)
        h_lay.addWidget(self.cmb_sort)

        self.btn_order = QPushButton("升序 ↑")
        self.btn_order.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_order.setStyleSheet(
            """
            QPushButton {
                background: rgba(255, 255, 255, 14); border: 1px solid rgba(255,255,255,20);
                border-radius: 7px; padding: 5px 10px; font-size: 12px; color: #E2E8F0;
            }
            QPushButton:hover { background: rgba(255, 255, 255, 26); }
            """
        )
        self.btn_order.clicked.connect(self._toggle_order)
        h_lay.addWidget(self.btn_order)

        # Recursive subfolder toggle
        self.chk_recursive = QCheckBox("包含子文件夹")
        self.chk_recursive.setStyleSheet(
            """
            QCheckBox { background: transparent; border: none; font-size: 12px; color: #CBD5E1; spacing: 6px; }
            QCheckBox::indicator { width: 15px; height: 15px; border-radius: 4px; border: 1px solid rgba(255,255,255,65); background: rgba(255,255,255,10); }
            QCheckBox::indicator:checked { background: #0A84FF; border: 1px solid #0A84FF; }
            """
        )
        self.chk_recursive.toggled.connect(self.recursive_changed.emit)
        h_lay.addWidget(self.chk_recursive)

        h_lay.addStretch(1)

        lbl_sz = QLabel("缩略图")
        lbl_sz.setStyleSheet("font-size: 12px; color: #94A3B8; border: none; background: transparent;")
        h_lay.addWidget(lbl_sz)

        self.slider_size = QSlider(Qt.Orientation.Horizontal)
        self.slider_size.setRange(110, 300)
        self.slider_size.setValue(self._thumb_size)
        self.slider_size.setFixedWidth(110)
        self.slider_size.valueChanged.connect(self._on_size_changed)
        h_lay.addWidget(self.slider_size)

        root.addWidget(hdr)

        # Grid list
        self.grid = QListWidget()
        self.grid.setViewMode(QListWidget.ViewMode.IconMode)
        self.grid.setResizeMode(QListWidget.ResizeMode.Adjust)
        self.grid.setMovement(QListWidget.Movement.Static)
        self.grid.setWrapping(True)
        self.grid.setWordWrap(True)
        self.grid.setUniformItemSizes(True)
        self.grid.setSpacing(10)
        self.grid.setStyleSheet(
            """
            QListWidget {
                background: transparent;
                border: none;
            }
            QListWidget::item {
                background: rgba(255, 255, 255, 8);
                border: 2px solid transparent;
                border-radius: 12px;
                padding: 8px;
                color: #CBD5E1;
                font-size: 11px;
            }
            QListWidget::item:hover {
                background: rgba(255, 255, 255, 18);
                border: 2px solid rgba(255, 255, 255, 55);
            }
            QListWidget::item:selected {
                background: rgba(10, 132, 255, 42);
                border: 2px solid #0A84FF;
                color: #FFFFFF;
            }
            """
        )
        self.grid.itemDoubleClicked.connect(self._on_item_activated)
        self.grid.itemActivated.connect(self._on_item_activated)
        self.grid.setContextMenuPolicy(Qt.ContextMenuPolicy.CustomContextMenu)
        self.grid.customContextMenuRequested.connect(self._on_context_menu)
        self.grid.verticalScrollBar().valueChanged.connect(self._request_visible_thumbs)
        root.addWidget(self.grid, 1)

        self._update_grid_metrics()
        self._cache.thumbnail_ready.connect(self._on_thumb_ready)

    def sync_controls(self, sort_mode: str, descending: bool, recursive: bool) -> None:
        self.cmb_sort.blockSignals(True)
        if sort_mode in self._sort_keys:
            self.cmb_sort.setCurrentIndex(self._sort_keys.index(sort_mode))
        self.cmb_sort.blockSignals(False)

        self._descending = descending
        self.btn_order.setText("降序 ↓" if descending else "升序 ↑")

        self.chk_recursive.blockSignals(True)
        self.chk_recursive.setChecked(recursive)
        self.chk_recursive.blockSignals(False)

    def _toggle_order(self) -> None:
        self._descending = not self._descending
        self.btn_order.setText("降序 ↓" if self._descending else "升序 ↑")
        self._emit_sort()

    def _emit_sort(self) -> None:
        mode = self.cmb_sort.currentData() or SortMode.NAME
        self.sort_changed.emit(mode, self._descending)

    def _on_size_changed(self, value: int) -> None:
        self._thumb_size = value
        self._placeholder_icon = None
        self._loaded_icon_rows.clear()
        self._update_grid_metrics()
        self.thumb_size_changed.emit(value)
        self._request_visible_thumbs()

    def _update_grid_metrics(self) -> None:
        s = self._thumb_size
        self.grid.setIconSize(QSize(s, s))
        self.grid.setGridSize(QSize(s + 26, s + 44))

    def _make_placeholder(self) -> QIcon:
        s = self._thumb_size
        dpr = max(1.0, self.devicePixelRatioF())
        px = max(s, int(round(s * dpr)))
        pm = QPixmap(px, px)
        pm.fill(Qt.GlobalColor.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        path = QPainterPath()
        r = 8.0 * dpr
        path.addRoundedRect(QRectF(0.0, 0.0, float(px), float(px)), r, r)
        p.fillPath(path, QColor(28, 30, 38, 210))
        p.end()
        pm.setDevicePixelRatio(dpr)
        return QIcon(pm)

    def _format_thumb(self, pix: QPixmap) -> QIcon:
        s = self._thumb_size
        dpr = max(1.0, self.devicePixelRatioF())
        px = max(s, int(round(s * dpr)))
        out = QPixmap(px, px)
        out.fill(Qt.GlobalColor.transparent)
        scaled = pix.scaled(px, px, Qt.AspectRatioMode.KeepAspectRatio, Qt.TransformationMode.SmoothTransformation)
        scaled.setDevicePixelRatio(1.0)
        p = QPainter(out)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        dx = (px - scaled.width()) * 0.5
        dy = (px - scaled.height()) * 0.5
        clip = QPainterPath()
        r = 8.0 * dpr
        clip.addRoundedRect(QRectF(dx, dy, float(scaled.width()), float(scaled.height())), r, r)
        p.setClipPath(clip)
        p.drawPixmap(QRectF(dx, dy, float(scaled.width()), float(scaled.height())), scaled, QRectF(scaled.rect()))
        p.end()
        out.setDevicePixelRatio(dpr)
        return QIcon(out)

    def set_images(self, paths: list[str], current_path: str | None = None) -> None:
        self._all_paths = list(paths)
        self._apply_filter(self.edit_search.text(), current_path)

    def _apply_filter(self, query: str = "", select_path: str | None = None) -> None:
        q = query.strip().lower()
        if q:
            self._visible_paths = [p for p in self._all_paths if q in os.path.basename(p).lower()]
        else:
            self._visible_paths = list(self._all_paths)

        self._path_to_row.clear()
        self._loaded_icon_rows.clear()
        placeholder = self._make_placeholder()
        self._placeholder_icon = placeholder
        sel_norm = os.path.normcase(os.path.normpath(select_path)) if select_path else None
        sel_row = -1

        self.grid.setUpdatesEnabled(False)
        try:
            self.grid.clear()
            for idx, p in enumerate(self._visible_paths):
                norm = os.path.normpath(p)
                self._path_to_row[os.path.normcase(norm)] = idx
                name = os.path.basename(p)
                display = name if len(name) <= 22 else name[:19] + "…"
                item = QListWidgetItem(placeholder, display)
                item.setData(Qt.ItemDataRole.UserRole, norm)
                item.setToolTip(p)
                self.grid.addItem(item)
                if sel_norm and os.path.normcase(norm) == sel_norm:
                    sel_row = idx

            self.lbl_count.setText(f"{len(self._visible_paths)} / {len(self._all_paths)} 张图片")
            if sel_row >= 0:
                self.grid.setCurrentRow(sel_row)
                self.grid.scrollToItem(self.grid.item(sel_row), QListWidget.ScrollHint.PositionAtCenter)
        finally:
            self.grid.setUpdatesEnabled(True)

        self._request_visible_thumbs()

    def _set_row_icon_bounded(self, row: int, pix: QPixmap) -> None:
        item = self.grid.item(row)
        if not item:
            return
        item.setIcon(self._format_thumb(pix))
        self._loaded_icon_rows[row] = None
        self._loaded_icon_rows.move_to_end(row)
        if len(self._loaded_icon_rows) > 300:
            evict_row, _ = self._loaded_icon_rows.popitem(last=False)
            evict_item = self.grid.item(evict_row)
            if evict_item is not None and self._placeholder_icon is not None:
                evict_item.setIcon(self._placeholder_icon)

    def _request_visible_thumbs(self) -> None:
        if not self.isVisible() or not self._visible_paths:
            return
        vp = self.grid.viewport()
        top_item = self.grid.itemAt(20, 20)
        bot_item = self.grid.itemAt(max(20, vp.width() - 30), max(20, vp.height() - 20))
        start = self.grid.row(top_item) if top_item else 0
        end = self.grid.row(bot_item) if bot_item else min(len(self._visible_paths) - 1, start + 40)
        start = max(0, start - 12)
        end = min(len(self._visible_paths) - 1, end + 18)

        for i in range(start, end + 1):
            p = self._visible_paths[i]
            pix = self._cache.request_thumbnail(p, size=260)
            if pix is not None:
                self._set_row_icon_bounded(i, pix)

    def _on_thumb_ready(self, path: str, pix: QPixmap) -> None:
        row = self._path_to_row.get(os.path.normcase(os.path.normpath(path)))
        if row is not None and 0 <= row < self.grid.count():
            self._set_row_icon_bounded(row, pix)

    def _on_item_activated(self, item: QListWidgetItem) -> None:
        path = item.data(Qt.ItemDataRole.UserRole)
        if path:
            self.image_activated.emit(path)

    def _on_context_menu(self, pos: QPoint) -> None:
        item = self.grid.itemAt(pos)
        if item is None:
            return
        path = item.data(Qt.ItemDataRole.UserRole)
        if path:
            self.thumb_context_requested.emit(path, self.grid.viewport().mapToGlobal(pos))

    def showEvent(self, event) -> None:
        super().showEvent(event)
        self._request_visible_thumbs()
