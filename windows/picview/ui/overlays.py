"""Auto-hiding frosted floating overlays: title bar, bottom pill toolbar, edge arrows, GIF bar, HUD toast."""

from __future__ import annotations

from PySide6.QtCore import QEasingCurve, QPoint, QPropertyAnimation, QRect, QRectF, QSize, Qt, QTimer, Signal
from PySide6.QtGui import QColor, QMouseEvent, QPainter, QPainterPath
from PySide6.QtWidgets import (
    QComboBox,
    QFrame,
    QGraphicsDropShadowEffect,
    QGraphicsOpacityEffect,
    QHBoxLayout,
    QLabel,
    QMenu,
    QPushButton,
    QSlider,
    QWidget,
)

from ..core.config import DoubleClickAction, OpeningMode, WindowStrategy
from .theme import SmoothButton, get_app_icon, get_icon, paint_frosted_panel


def _add_shadow(widget: QWidget, blur: int = 24, y_offset: int = 6, alpha: int = 120) -> None:
    eff = QGraphicsDropShadowEffect(widget)
    eff.setBlurRadius(blur)
    eff.setOffset(0, y_offset)
    eff.setColor(QColor(0, 0, 0, alpha))
    widget.setGraphicsEffect(eff)


class IconButton(QPushButton):
    """Anti-aliased vector square/pill icon button (no QSS border-radius jaggies)."""

    def __init__(
        self,
        icon_name: str,
        tooltip: str = "",
        size: int = 32,
        icon_px: int = 17,
        danger: bool = False,
        parent: QWidget | None = None,
    ) -> None:
        super().__init__(parent)
        self._icon_name = icon_name
        self._icon_px = icon_px
        self._danger = danger
        self._active = False
        self._hovered = False
        self._pressed = False
        self.setFixedSize(size, size)
        self.setIconSize(QSize(icon_px, icon_px))
        self.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setToolTip(tooltip)
        self.setStyleSheet("QPushButton { background: transparent; border: none; padding: 0px; }")
        self.set_active(False)

    def set_icon_name(self, name: str) -> None:
        self._icon_name = name
        self._refresh_style()

    def set_active(self, active: bool) -> None:
        self._active = active
        self._refresh_style()

    def setEnabled(self, enabled: bool) -> None:
        super().setEnabled(enabled)
        self._refresh_style()

    def _refresh_style(self) -> None:
        if not self.isEnabled():
            color = "#64748B"
        else:
            color = "#FFFFFF" if self._active else "#F1F5F9"
        self.setIcon(get_icon(self._icon_name, color, self._icon_px))
        self.update()

    def enterEvent(self, event) -> None:
        self._hovered = True
        self.update()
        super().enterEvent(event)

    def leaveEvent(self, event) -> None:
        self._hovered = False
        self._pressed = False
        self.update()
        super().leaveEvent(event)

    def mousePressEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self._pressed = True
            self.update()
        super().mousePressEvent(event)

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        self._pressed = False
        self.update()
        super().mouseReleaseEvent(event)

    def paintEvent(self, event) -> None:
        w = float(self.width())
        h = float(self.height())
        if w <= 2.0 or h <= 2.0:
            return
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)

        bg: QColor | None = None
        if self.isEnabled():
            if self._danger:
                if self._pressed:
                    bg = QColor(220, 38, 38, 235)
                elif self._hovered:
                    bg = QColor(239, 68, 68, 210)
            elif self._active:
                bg = QColor(10, 132, 255, 240 if (self._hovered or self._pressed) else 215)
            elif self._pressed:
                bg = QColor(255, 255, 255, 38)
            elif self._hovered:
                bg = QColor(255, 255, 255, 24)

        if bg is not None:
            path = QPainterPath()
            rect_f = QRectF(1.0, 1.0, max(1.0, w - 2.0), max(1.0, h - 2.0))
            r = min(8.0, rect_f.width() * 0.5, rect_f.height() * 0.5)
            path.addRoundedRect(rect_f, r, r)
            p.fillPath(path, bg)

        cx = int(round((self.width() - self._icon_px) * 0.5))
        cy = int(round((self.height() - self._icon_px) * 0.5))
        self.icon().paint(p, QRect(cx, cy, self._icon_px, self._icon_px))


class FloatingTitleBar(QWidget):
    """Minimalist frosted top overlay bar with drag-to-move, image meta pills, strategy menu, and window controls."""

    drag_requested = Signal()
    double_click_maximize = Signal()
    minimize_clicked = Signal()
    maximize_clicked = Signal()
    close_clicked = Signal()
    always_on_top_toggled = Signal()
    pin_clicked = Signal()
    open_file_clicked = Signal()
    strategy_selected = Signal(str)
    double_click_action_selected = Signal(str)
    opening_mode_selected = Signal(str)
    toolbar_mode_selected = Signal(bool)  # True = PotPlayer auto-hide, False = Always visible

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setMouseTracking(True)
        self.setFixedHeight(44)
        self.setObjectName("FloatingTitleBar")
        self.setStyleSheet("QWidget#FloatingTitleBar { background: transparent; border: none; }")

        lay = QHBoxLayout(self)
        lay.setContentsMargins(12, 4, 10, 4)
        lay.setSpacing(6)

        # App icon (click to open file)
        self.btn_logo = SmoothButton(
            "",
            radius=7.0,
            bg=QColor(0, 0, 0, 0),
            hover_bg=QColor(255, 255, 255, 20),
            pressed_bg=QColor(255, 255, 255, 34),
            pad_x=0,
            pad_y=0,
        )
        self.btn_logo.setIcon(get_app_icon(24))
        self.btn_logo.setIconSize(QSize(20, 20))
        self.btn_logo.setFixedSize(28, 28)
        self.btn_logo.setToolTip("打开图片 (Ctrl+O)")
        self.btn_logo.clicked.connect(self.open_file_clicked.emit)
        lay.addWidget(self.btn_logo)

        # File name (transparent to mouse so dragging works right over text)
        self.lbl_title = QLabel("WhiteSee")
        self.lbl_title.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self.lbl_title.setStyleSheet("font-size: 13px; font-weight: 600; color: #F1F5F9; background: transparent;")
        lay.addWidget(self.lbl_title)

        # Index badge [3 / 42]
        self.lbl_index = QLabel("")
        self.lbl_index.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self.lbl_index.setStyleSheet(
            """
            font-size: 11px; font-weight: 500; color: rgba(226, 232, 240, 210);
            background: rgba(255, 255, 255, 18); border-radius: 6px; padding: 2px 7px;
            """
        )
        self.lbl_index.setVisible(False)
        lay.addWidget(self.lbl_index)

        # Resolution & format pill
        self.lbl_meta = QLabel("")
        self.lbl_meta.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self.lbl_meta.setStyleSheet("font-size: 11px; color: rgba(203, 213, 225, 165); background: transparent; margin-left: 4px;")
        lay.addWidget(self.lbl_meta)

        lay.addStretch(1)

        # Zoom pill
        self.lbl_zoom = QLabel("")
        self.lbl_zoom.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self.lbl_zoom.setStyleSheet(
            """
            font-size: 11px; font-weight: 600; color: #93C5FD;
            background: rgba(10, 132, 255, 34); border: 1px solid rgba(10, 132, 255, 68);
            border-radius: 6px; padding: 2px 8px;
            """
        )
        self.lbl_zoom.setVisible(False)
        lay.addWidget(self.lbl_zoom)

        # Window strategy & double-click quick menu
        self.btn_strategy = IconButton("window_mode", "窗口策略与双击行为", size=30, icon_px=16)
        self.btn_strategy.clicked.connect(self._show_strategy_menu)
        lay.addWidget(self.btn_strategy)

        # Always on top
        self.btn_top = IconButton("top", "窗口置顶 (Ctrl+T)", size=30, icon_px=16)
        self.btn_top.clicked.connect(self.always_on_top_toggled.emit)
        lay.addWidget(self.btn_top)

        # Quick desktop pin
        self.btn_pin = IconButton("pin", "贴图/钉图到桌面 (P)", size=30, icon_px=16)
        self.btn_pin.clicked.connect(self.pin_clicked.emit)
        lay.addWidget(self.btn_pin)

        # Subtle divider
        div = QFrame()
        div.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        div.setFixedSize(1, 16)
        div.setStyleSheet("background: rgba(255, 255, 255, 26);")
        lay.addWidget(div)

        # Window controls
        self.btn_min = IconButton("minimize", "最小化", size=30, icon_px=16)
        self.btn_min.clicked.connect(self.minimize_clicked.emit)
        lay.addWidget(self.btn_min)

        self.btn_max = IconButton("maximize", "最大化 / 还原", size=30, icon_px=16)
        self.btn_max.clicked.connect(self.maximize_clicked.emit)
        lay.addWidget(self.btn_max)

        self.btn_close = IconButton("close", "关闭 (Esc)", size=30, icon_px=16, danger=True)
        self.btn_close.clicked.connect(self.close_clicked.emit)
        lay.addWidget(self.btn_close)

        self._current_strategy = WindowStrategy.SMART_FIT
        self._current_dblclick = DoubleClickAction.FULLSCREEN
        self._current_opening_mode = OpeningMode.DIFFERENT_FOLDER
        self._auto_hide_toolbar = True
        self._compact_mode = False
        self._full_title = "WhiteSee"
        self._index_visible_requested = False
        self._zoom_visible_requested = False
        self._drag_press_global: QPoint | None = None
        self._win_start_pos: QPoint = QPoint()
        self._dragging_win: bool = False

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        paint_frosted_panel(self, p, radius=0.0, tint=QColor(10, 11, 15, 174), border_alpha=24, edge_mode="bottom")

    def set_strategy(self, strategy: str) -> None:
        self._current_strategy = strategy

    def set_double_click_action(self, action: str) -> None:
        self._current_dblclick = action

    def set_opening_mode(self, mode: str) -> None:
        self._current_opening_mode = mode

    def set_toolbar_auto_hide(self, auto_hide: bool) -> None:
        self._auto_hide_toolbar = auto_hide

    def _show_strategy_menu(self) -> None:
        menu = QMenu(self)
        hdr1 = menu.addAction("窗口适应策略")
        hdr1.setEnabled(False)
        for key, label in WindowStrategy.LABELS.items():
            act = menu.addAction(("✓  " if key == self._current_strategy else "    ") + label)
            act.triggered.connect(lambda _c=False, k=key: self.strategy_selected.emit(k))

        menu.addSeparator()
        hdr2 = menu.addAction("双击图片行为（Shift+双击触发另一项）")
        hdr2.setEnabled(False)
        for key, label in DoubleClickAction.LABELS.items():
            act = menu.addAction(("✓  " if key == self._current_dblclick else "    ") + label)
            act.triggered.connect(lambda _c=False, k=key: self.double_click_action_selected.emit(k))

        menu.addSeparator()
        hdr_open = menu.addAction("打开方式（多窗口）")
        hdr_open.setEnabled(False)
        for key, label in OpeningMode.LABELS.items():
            act = menu.addAction(("✓  " if key == self._current_opening_mode else "    ") + label)
            act.triggered.connect(lambda _c=False, k=key: self.opening_mode_selected.emit(k))

        menu.addSeparator()
        hdr3 = menu.addAction("底部工具栏模式")
        hdr3.setEnabled(False)
        act_auto = menu.addAction(
            ("✓  " if self._auto_hide_toolbar else "    ") + "自动隐藏（仅鼠标在照片移动时显示）"
        )
        act_auto.triggered.connect(lambda: self.toolbar_mode_selected.emit(True))
        act_always = menu.addAction(
            ("✓  " if not self._auto_hide_toolbar else "    ") + "始终显示（一直在）"
        )
        act_always.triggered.connect(lambda: self.toolbar_mode_selected.emit(False))

        menu.exec(self.btn_strategy.mapToGlobal(self.btn_strategy.rect().bottomLeft()))

    def _refresh_title_elide(self, width: int | None = None) -> None:
        total_w = int(width if width is not None else self.width())
        if self._compact_mode:
            reserved = 185 if total_w < 500 else 245
            max_w = max(80, total_w - reserved)
            fm = self.lbl_title.fontMetrics()
            self.lbl_title.setText(fm.elidedText(self._full_title, Qt.TextElideMode.ElideMiddle, max_w))
        else:
            self.lbl_title.setText(self._full_title)

    def set_compact_mode(self, compact: bool, width: int = 1080) -> None:
        compact = bool(compact)
        self._compact_mode = compact
        self.setFixedHeight(36 if compact else 44)
        lay = self.layout()
        if lay is not None:
            if compact:
                lay.setContentsMargins(10, 2, 8, 2)
                lay.setSpacing(4)
            else:
                lay.setContentsMargins(12, 4, 10, 4)
                lay.setSpacing(6)
        self.lbl_meta.setVisible(not compact)
        self.lbl_zoom.setVisible((not compact) and self._zoom_visible_requested)
        self.btn_strategy.setVisible(not compact)
        self.btn_pin.setVisible(not compact)
        self.lbl_index.setVisible(self._index_visible_requested and (not compact or width >= 500))
        self._refresh_title_elide(width)

    def resizeEvent(self, event) -> None:
        super().resizeEvent(event)
        if self._compact_mode:
            self._refresh_title_elide(self.width())

    def update_info(self, name: str, index: int, total: int, meta_text: str) -> None:
        self._full_title = name if name else "WhiteSee"
        self._refresh_title_elide()
        if total > 0 and index >= 0:
            self.lbl_index.setText(f"{index + 1} / {total}")
            self._index_visible_requested = True
        else:
            self._index_visible_requested = False
        self.lbl_index.setVisible(self._index_visible_requested and (not self._compact_mode or self.width() >= 500))
        self.lbl_meta.setText(meta_text)

    def update_zoom(self, zoom: float, visible: bool = True) -> None:
        self._zoom_visible_requested = bool(visible)
        self.lbl_zoom.setVisible(self._zoom_visible_requested and not self._compact_mode)
        if visible:
            self.lbl_zoom.setText(f"{round(zoom * 100)}%")

    def set_maximized_state(self, is_max: bool) -> None:
        self.btn_max.set_icon_name("restore" if is_max else "maximize")

    def set_always_on_top(self, on_top: bool) -> None:
        self.btn_top.set_active(on_top)

    def mousePressEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            win = self.window()
            if win and not win.isFullScreen():
                self._drag_press_global = event.globalPosition().toPoint()
                self._win_start_pos = win.pos()
                self._dragging_win = False
            event.accept()

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        if self._drag_press_global is not None and (event.buttons() & Qt.MouseButton.LeftButton):
            win = self.window()
            if win and not win.isFullScreen():
                gpos = event.globalPosition().toPoint()
                delta = gpos - self._drag_press_global
                if self._dragging_win or delta.manhattanLength() >= 3:
                    self._dragging_win = True
                    if win.isMaximized():
                        ratio_x = event.position().x() / max(1, self.width())
                        win.showNormal()
                        self.set_maximized_state(False)
                        new_x = int(gpos.x() - win.width() * ratio_x)
                        new_y = int(gpos.y() - event.position().y())
                        self._win_start_pos = QPoint(new_x, new_y)
                        self._drag_press_global = gpos
                        win.move(self._win_start_pos)
                    else:
                        win.move(self._win_start_pos + delta)
            event.accept()
            return
        super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self._drag_press_global = None
            self._dragging_win = False
            event.accept()
            return
        super().mouseReleaseEvent(event)

    def mouseDoubleClickEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self._drag_press_global = None
            self._dragging_win = False
            self.double_click_maximize.emit()
            event.accept()


class FloatingToolBar(QWidget):
    """macOS Picview-style floating dark frosted capsule toolbar at the bottom center."""

    prev_clicked = Signal()
    next_clicked = Signal()
    zoom_out_clicked = Signal()
    fit_or_actual_clicked = Signal()
    zoom_in_clicked = Signal()
    rotate_ccw_clicked = Signal()
    rotate_cw_clicked = Signal()
    flip_h_clicked = Signal()
    crop_clicked = Signal()
    undo_clicked = Signal()
    export_clicked = Signal()
    pin_clicked = Signal()
    ocr_clicked = Signal()
    compare_clicked = Signal()
    filmstrip_clicked = Signal()
    gallery_clicked = Signal()
    info_clicked = Signal()
    slideshow_clicked = Signal()
    copy_clicked = Signal()
    trash_clicked = Signal()
    fullscreen_clicked = Signal()
    settings_clicked = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setObjectName("FloatingPillBar")
        self.setStyleSheet("QWidget#FloatingPillBar { background: transparent; border: none; }")
        self.setFixedHeight(48)

        lay = QHBoxLayout(self)
        lay.setContentsMargins(10, 6, 10, 6)
        lay.setSpacing(2)

        def _div() -> QFrame:
            d = QFrame()
            d.setFixedSize(1, 20)
            d.setStyleSheet("background: rgba(255, 255, 255, 22); margin: 0 2px;")
            return d

        self.btn_prev = IconButton("prev", "上一张 (←)", 32, 17)
        self.btn_next = IconButton("next", "下一张 (→)", 32, 17)

        self.btn_zoom_out = IconButton("zoom_out", "缩小 (-)", 32, 17)
        self.btn_fit = IconButton("actual", "1:1 原图 / 适应窗口 (1 / 0)", 32, 17)
        self.btn_zoom_in = IconButton("zoom_in", "放大 (+)", 32, 17)

        self.btn_rot_l = IconButton("rotate_left", "向左旋转 90° (L)", 32, 17)
        self.btn_rot_r = IconButton("rotate_right", "向右旋转 90° (R)", 32, 17)
        self.btn_flip = IconButton("flip_h", "水平镜像 (H)", 32, 17)
        self.btn_crop = IconButton("crop", "裁剪与去透明边 (C)", 32, 17)
        self.btn_undo = IconButton("undo", "撤销编辑 (Ctrl+Z)", 32, 17)
        self.btn_undo.setEnabled(False)

        self.btn_pin = IconButton("pin", "贴图/钉图到桌面 (P)", 32, 17)
        self.btn_ocr = IconButton("ocr", "离线 OCR 识字 (O)", 32, 17)
        self.btn_compare = IconButton("compare", "A/B 图片与视频对比 (B)", 32, 17)

        self.btn_filmstrip = IconButton("filmstrip", "底部缩略图胶片条 (T)", 32, 17)
        self.btn_gallery = IconButton("gallery", "网格画廊浏览 (G)", 32, 17)
        self.btn_info = IconButton("info", "EXIF 与直方图面板 (I)", 32, 17)
        self.btn_slide = IconButton("slideshow", "幻灯片自动播放 (S)", 32, 17)

        self.btn_export = IconButton("export", "导出图片副本 (Ctrl+S)", 32, 17)
        self.btn_copy = IconButton("copy", "复制图片到剪贴板 (Ctrl+C)", 32, 17)
        self.btn_trash = IconButton("trash", "移至回收站 (Delete)", 32, 17, danger=True)
        self.btn_full = IconButton("fullscreen", "沉浸全屏 (F / F11)", 32, 17)
        self.btn_settings = IconButton("settings", "偏好设置 (,)", 32, 17)

        items = [
            self.btn_prev, self.btn_next, _div(),
            self.btn_zoom_out, self.btn_fit, self.btn_zoom_in, _div(),
            self.btn_rot_l, self.btn_rot_r, self.btn_flip, self.btn_crop, self.btn_undo, _div(),
            self.btn_pin, self.btn_ocr, self.btn_compare, _div(),
            self.btn_filmstrip, self.btn_gallery, self.btn_info, self.btn_slide, _div(),
            self.btn_export, self.btn_copy, self.btn_trash, self.btn_full, self.btn_settings,
        ]
        for w in items:
            lay.addWidget(w)

        self.btn_prev.clicked.connect(self.prev_clicked.emit)
        self.btn_next.clicked.connect(self.next_clicked.emit)
        self.btn_zoom_out.clicked.connect(self.zoom_out_clicked.emit)
        self.btn_fit.clicked.connect(self.fit_or_actual_clicked.emit)
        self.btn_zoom_in.clicked.connect(self.zoom_in_clicked.emit)
        self.btn_rot_l.clicked.connect(self.rotate_ccw_clicked.emit)
        self.btn_rot_r.clicked.connect(self.rotate_cw_clicked.emit)
        self.btn_flip.clicked.connect(self.flip_h_clicked.emit)
        self.btn_crop.clicked.connect(self.crop_clicked.emit)
        self.btn_undo.clicked.connect(self.undo_clicked.emit)
        self.btn_pin.clicked.connect(self.pin_clicked.emit)
        self.btn_ocr.clicked.connect(self.ocr_clicked.emit)
        self.btn_compare.clicked.connect(self.compare_clicked.emit)
        self.btn_filmstrip.clicked.connect(self.filmstrip_clicked.emit)
        self.btn_gallery.clicked.connect(self.gallery_clicked.emit)
        self.btn_info.clicked.connect(self.info_clicked.emit)
        self.btn_slide.clicked.connect(self.slideshow_clicked.emit)
        self.btn_export.clicked.connect(self.export_clicked.emit)
        self.btn_copy.clicked.connect(self.copy_clicked.emit)
        self.btn_trash.clicked.connect(self.trash_clicked.emit)
        self.btn_full.clicked.connect(self.fullscreen_clicked.emit)
        self.btn_settings.clicked.connect(self.settings_clicked.emit)

        self.adjustSize()

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        paint_frosted_panel(self, p, radius=16.0, tint=QColor(12, 13, 17, 174), border_alpha=34)


class AnimControlBar(QWidget):
    """Compact floating playback control bar for animated GIF / WebP files."""

    play_pause_clicked = Signal()
    step_prev_clicked = Signal()
    step_next_clicked = Signal()
    seek_requested = Signal(int)
    speed_changed = Signal(int)

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setObjectName("AnimBar")
        self.setStyleSheet("QWidget#AnimBar { background: transparent; border: none; }")
        self.setFixedHeight(36)

        lay = QHBoxLayout(self)
        lay.setContentsMargins(10, 4, 10, 4)
        lay.setSpacing(6)

        self.btn_play = IconButton("pause", "播放 / 暂停 (Space)", 26, 14)
        self.btn_step_b = IconButton("step_back", "上一帧 ([)", 26, 14)
        self.btn_step_f = IconButton("step_forward", "下一帧 (])", 26, 14)

        self.slider = QSlider(Qt.Orientation.Horizontal)
        self.slider.setFixedWidth(140)
        self.slider.setRange(0, 1)

        self.lbl_frame = QLabel("1 / 1")
        self.lbl_frame.setStyleSheet("font-size: 11px; color: #CBD5E1; min-width: 44px; background: transparent;")
        self.lbl_frame.setAlignment(Qt.AlignmentFlag.AlignCenter)

        self.cmb_speed = QComboBox()
        self.cmb_speed.addItems(["0.5x", "1.0x", "1.5x", "2.0x"])
        self.cmb_speed.setCurrentIndex(1)
        self.cmb_speed.setFixedSize(62, 24)
        self.cmb_speed.setStyleSheet(
            """
            QComboBox { background: rgba(255,255,255,14); border: none; border-radius: 6px; padding: 1px 6px; font-size: 11px; }
            """
        )

        lay.addWidget(self.btn_step_b)
        lay.addWidget(self.btn_play)
        lay.addWidget(self.btn_step_f)
        lay.addWidget(self.slider)
        lay.addWidget(self.lbl_frame)
        lay.addWidget(self.cmb_speed)

        self._updating_slider = False
        self.btn_play.clicked.connect(self.play_pause_clicked.emit)
        self.btn_step_b.clicked.connect(self.step_prev_clicked.emit)
        self.btn_step_f.clicked.connect(self.step_next_clicked.emit)
        self.slider.valueChanged.connect(self._on_slider_changed)
        self.cmb_speed.currentIndexChanged.connect(self._on_speed)
        self.adjustSize()

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        paint_frosted_panel(self, p, radius=12.0, tint=QColor(12, 13, 17, 176), border_alpha=32)

    def _on_slider_changed(self, val: int) -> None:
        if not self._updating_slider:
            self.seek_requested.emit(val)

    def _on_speed(self, idx: int) -> None:
        speeds = [50, 100, 150, 200]
        self.speed_changed.emit(speeds[idx])

    def set_playing(self, playing: bool) -> None:
        self.btn_play.set_icon_name("pause" if playing else "play")

    def update_frame(self, current: int, total: int) -> None:
        self._updating_slider = True
        self.slider.setRange(0, max(0, total - 1))
        self.slider.setValue(current)
        self.lbl_frame.setText(f"{current + 1} / {total}")
        self._updating_slider = False


class EdgeNavButton(QPushButton):
    """Anti-aliased circular frosted glass navigation button (< and >)."""

    def __init__(self, direction: str, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._icon_name = "prev" if direction == "prev" else "next"
        self._hovered = False
        self._pressed = False
        self.setFixedSize(44, 44)
        self.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setToolTip("上一张 (←)" if direction == "prev" else "下一张 (→)")
        self.setStyleSheet("QPushButton { background: transparent; border: none; }")

    def enterEvent(self, event) -> None:
        self._hovered = True
        self.update()
        super().enterEvent(event)

    def leaveEvent(self, event) -> None:
        self._hovered = False
        self._pressed = False
        self.update()
        super().leaveEvent(event)

    def mousePressEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self._pressed = True
            self.update()
        super().mousePressEvent(event)

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        self._pressed = False
        self.update()
        super().mouseReleaseEvent(event)

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        if self._pressed:
            tint = QColor(10, 132, 255, 232)
            border_alpha = 90
        elif self._hovered:
            tint = QColor(10, 132, 255, 200)
            border_alpha = 72
        else:
            tint = QColor(14, 15, 20, 160)
            border_alpha = 36
        paint_frosted_panel(self, p, circle=True, tint=tint, border_alpha=border_alpha)
        ico = get_icon(self._icon_name, "#FFFFFF", 22)
        cx = (self.width() - 22) // 2
        cy = (self.height() - 22) // 2
        ico.paint(p, QRect(cx, cy, 22, 22))


class ToastHUD(QLabel):
    """Sleek floating macOS-style translucent HUD pill for zoom % and action feedback."""

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent, Qt.WindowType.ToolTip | Qt.WindowType.FramelessWindowHint)
        self.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, True)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setStyleSheet(
            """
            QLabel {
                background: transparent;
                border: none;
                color: #F8FAFC;
                padding: 8px 18px;
                font-size: 13px;
                font-weight: 500;
            }
            """
        )
        self.setWindowOpacity(0.0)

        self._anim = QPropertyAnimation(self, b"windowOpacity", self)
        self._anim.setDuration(220)
        self._anim.setEasingCurve(QEasingCurve.Type.OutCubic)
        self._anim.finished.connect(self._on_anim_done)

        self._timer = QTimer(self)
        self._timer.setSingleShot(True)
        self._timer.timeout.connect(self._fade_out)
        self.hide()

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        paint_frosted_panel(
            self,
            p,
            radius=max(10.0, self.height() / 2.0),
            tint=QColor(12, 13, 17, 204),
            border_alpha=38,
        )
        super().paintEvent(event)

    def show_message(self, text: str, duration_ms: int = 1250) -> None:
        self.setText(text)
        self.adjustSize()
        if self.parentWidget():
            parent_w = self.parentWidget()
            pw = parent_w.width()
            self.move(parent_w.mapToGlobal(QPoint((pw - self.width()) // 2, 62)))
        self.show()
        self.raise_()

        self._anim.stop()
        self._anim.setStartValue(self.windowOpacity())
        self._anim.setEndValue(1.0)
        self._anim.start()
        self._timer.start(duration_ms)

    def _fade_out(self) -> None:
        self._anim.stop()
        self._anim.setStartValue(self.windowOpacity())
        self._anim.setEndValue(0.0)
        self._anim.start()

    def _on_anim_done(self) -> None:
        if self.windowOpacity() <= 0.01:
            self.hide()
