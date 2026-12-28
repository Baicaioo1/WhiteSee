"""High-DPI interactive image canvas with smooth zoom, pan, animation, transforms, and OCR overlay."""

from __future__ import annotations

import math

from PySide6.QtCore import QPoint, QPointF, QRectF, QSize, Qt, QTimer, Signal
from PySide6.QtGui import (
    QBrush,
    QColor,
    QCursor,
    QFont,
    QImage,
    QMouseEvent,
    QMovie,
    QPainter,
    QPainterPath,
    QPen,
    QPixmap,
    QTransform,
    QWheelEvent,
)
from PySide6.QtWidgets import QHBoxLayout, QLabel, QPushButton, QVBoxLayout, QWidget

from ..core.config import WindowStrategy
from ..core.crop_engine import (
    CROP_ASPECT_PRESETS,
    clamp_crop_rect,
    fit_rect_to_ratio,
    resize_crop_handle,
    trim_transparent_bounds,
)
from ..core.ocr_engine import OcrLineBox, build_ocr_char_boxes
from PySide6.QtGui import QColor, QFont
from .theme import SmoothButton, get_app_icon, get_icon, paint_frosted_panel


class _GlassWelcomeCard(QWidget):
    """Anti-aliased obsidian frosted-glass card on the welcome screen."""

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        paint_frosted_panel(self, p, radius=20.0, tint=QColor(12, 13, 17, 172), border_alpha=32)


class EmptyWelcomeWidget(QWidget):
    """Minimalist dark frosted welcome screen when no image is loaded."""

    open_file_clicked = Signal()
    open_folder_clicked = Signal()
    paste_clicked = Signal()
    recent_clicked = Signal(str)
    clear_recent_clicked = Signal()
    associate_clicked = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground)
        layout = QVBoxLayout(self)
        layout.setAlignment(Qt.AlignmentFlag.AlignCenter)
        layout.setSpacing(14)

        card = _GlassWelcomeCard()
        card.setFixedWidth(440)
        card.setObjectName("WelcomeCard")
        c_lay = QVBoxLayout(card)
        c_lay.setContentsMargins(32, 34, 32, 28)
        c_lay.setSpacing(12)
        c_lay.setAlignment(Qt.AlignmentFlag.AlignCenter)

        icon_btn = QPushButton()
        icon_btn.setIcon(get_app_icon(64))
        icon_btn.setIconSize(QSize(64, 64))
        icon_btn.setFixedSize(68, 68)
        icon_btn.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        icon_btn.setStyleSheet("background: transparent; border: none;")
        c_lay.addWidget(icon_btn, 0, Qt.AlignmentFlag.AlignCenter)

        title = QLabel("WhiteSee")
        title.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        title.setAlignment(Qt.AlignmentFlag.AlignCenter)
        title.setStyleSheet("font-size: 24px; font-weight: 600; color: #F8FAFC; background: transparent;")
        c_lay.addWidget(title)

        sub = QLabel("拖放图片、视频或文件夹到此处开始浏览\n支持滚轮缩放 · 实况与视频 · 桌面贴图 · 离线 OCR")
        sub.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        sub.setAlignment(Qt.AlignmentFlag.AlignCenter)
        sub.setStyleSheet("font-size: 13px; color: rgba(230, 232, 236, 155); line-height: 1.5; background: transparent;")
        c_lay.addWidget(sub)

        open_row = QHBoxLayout()
        open_row.setContentsMargins(0, 12, 0, 2)
        open_row.addStretch(1)

        btn_open = SmoothButton(
            "打开图片",
            radius=10.0,
            bg=QColor("#0A84FF"),
            hover_bg=QColor("#1E90FF"),
            pressed_bg=QColor("#0070E0"),
            text_color=QColor("#FFFFFF"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=14,
            font_weight=QFont.Weight.DemiBold,
            pad_x=24,
            pad_y=10,
            icon_gap=7,
        )
        btn_open.setIcon(get_icon("image", "#FFFFFF", 17))
        btn_open.setIconSize(QSize(17, 17))
        btn_open.setMinimumWidth(216)
        btn_open.clicked.connect(self.open_file_clicked.emit)
        open_row.addWidget(btn_open)
        open_row.addStretch(1)
        c_lay.addLayout(open_row)

        sub_row = QHBoxLayout()
        sub_row.setSpacing(8)
        sub_row.setContentsMargins(0, 6, 0, 4)
        sub_row.addStretch(1)

        btn_folder = SmoothButton(
            "打开文件夹",
            radius=8.0,
            bg=QColor(255, 255, 255, 16),
            hover_bg=QColor(255, 255, 255, 28),
            pressed_bg=QColor(255, 255, 255, 40),
            border=QColor(255, 255, 255, 24),
            hover_border=QColor(255, 255, 255, 42),
            text_color=QColor(226, 232, 240, 225),
            hover_text_color=QColor("#FFFFFF"),
            font_size=12,
            font_weight=QFont.Weight.Medium,
            pad_x=13,
            pad_y=6,
            icon_gap=6,
        )
        btn_folder.setIcon(get_icon("folder", "#CBD5E1", 14))
        btn_folder.setIconSize(QSize(14, 14))
        btn_folder.clicked.connect(self.open_folder_clicked.emit)

        btn_assoc = SmoothButton(
            "关联图片格式 / 设为系统默认",
            radius=8.0,
            bg=QColor(10, 132, 255, 20),
            hover_bg=QColor(10, 132, 255, 52),
            pressed_bg=QColor(10, 132, 255, 76),
            border=QColor(10, 132, 255, 62),
            hover_border=QColor(10, 132, 255, 108),
            text_color=QColor("#BFDBFE"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=12,
            font_weight=QFont.Weight.Medium,
            pad_x=13,
            pad_y=6,
            icon_gap=6,
        )
        btn_assoc.setIcon(get_icon("window_mode", "#93C5FD", 14))
        btn_assoc.setIconSize(QSize(14, 14))
        btn_assoc.clicked.connect(self.associate_clicked.emit)

        sub_row.addWidget(btn_folder)
        sub_row.addWidget(btn_assoc)
        sub_row.addStretch(1)
        c_lay.addLayout(sub_row)

        hint = QLabel("提示：按 Ctrl+V 可直接粘贴剪贴板截图，按 P 可贴图置顶")
        hint.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        hint.setAlignment(Qt.AlignmentFlag.AlignCenter)
        hint.setStyleSheet("font-size: 11px; color: rgba(230, 232, 236, 110); background: transparent; margin-top: 4px;")
        c_lay.addWidget(hint)

        self._recent_box = QVBoxLayout()
        self._recent_box.setSpacing(4)
        c_lay.addLayout(self._recent_box)

        layout.addWidget(card)

    def mousePressEvent(self, event: QMouseEvent) -> None:
        event.ignore()

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        event.ignore()

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        event.ignore()

    def _clear_recent_widgets(self) -> None:
        while self._recent_box.count():
            item = self._recent_box.takeAt(0)
            w = item.widget()
            if w is not None:
                w.hide()
                w.setParent(None)
                w.deleteLater()
            elif item.layout() is not None:
                sub = item.layout()
                while sub.count():
                    si = sub.takeAt(0)
                    if si.widget():
                        si.widget().hide()
                        si.widget().setParent(None)
                        si.widget().deleteLater()

    def set_recent_files(self, paths: list[str], enabled: bool = True) -> None:
        self._clear_recent_widgets()
        if not enabled or not paths:
            return

        import os

        existing = [p for p in paths if os.path.exists(p)][:4]
        if not existing:
            return

        hdr_row = QHBoxLayout()
        hdr_row.setContentsMargins(2, 6, 2, 0)
        hdr = QLabel("最近打开")
        hdr.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        hdr.setStyleSheet("font-size: 11px; color: rgba(230,232,236,115); background: transparent;")
        hdr_row.addWidget(hdr)
        hdr_row.addStretch(1)

        btn_clr = QPushButton("清空")
        btn_clr.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        btn_clr.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_clr.setStyleSheet(
            """
            QPushButton {
                background: transparent; border: none; border-radius: 4px;
                padding: 2px 6px; font-size: 11px; color: rgba(148, 163, 184, 175);
            }
            QPushButton:hover { color: #F87171; background: rgba(255,255,255,14); }
            """
        )
        btn_clr.clicked.connect(self.clear_recent_clicked.emit)
        hdr_row.addWidget(btn_clr)
        self._recent_box.addLayout(hdr_row)

        for p in existing:
            name = os.path.basename(p)
            btn = QPushButton(f"  {name}")
            btn.setFocusPolicy(Qt.FocusPolicy.NoFocus)
            btn.setToolTip(p)
            btn.setCursor(Qt.CursorShape.PointingHandCursor)
            btn.setStyleSheet(
                """
                QPushButton {
                    text-align: left;
                    background: rgba(255, 255, 255, 10);
                    border: none;
                    border-radius: 7px;
                    padding: 6px 10px;
                    color: rgba(235, 238, 245, 210);
                    font-size: 12px;
                }
                QPushButton:hover { background: rgba(255, 255, 255, 24); }
                """
            )
            btn.clicked.connect(lambda _checked=False, path=p: self.recent_clicked.emit(path))
            self._recent_box.addWidget(btn)


class ImageCanvas(QWidget):
    """Smooth hardware-friendly QPainter canvas with zoom, pan, animation, transforms, and OCR boxes."""

    zoom_changed = Signal(float)
    mouse_activity = Signal(QPoint)
    wheel_navigate = Signal(int)  # -1 prev, +1 next
    ocr_box_clicked = Signal(str)
    anim_frame_changed = Signal(int, int)  # current_frame, total_frames
    anim_state_changed = Signal(bool)  # is_playing
    context_menu_requested = Signal(QPoint)
    text_selection_changed = Signal(str)
    image_double_clicked = Signal(QPointF, object)  # anchor_pos, Qt.KeyboardModifiers
    crop_rect_changed = Signal(int, int)  # crop_w, crop_h in image pixels
    image_edited = Signal()  # emitted after rotate, flip, crop commit, or undo

    MIN_ZOOM = 0.05
    MAX_ZOOM = 32.0
    MAX_UNDO_STEPS = 12

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setMouseTracking(True)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)

        self._base_qimage: QImage = QImage()
        self._video_qimage: QImage = QImage()
        self._transformed_pixmap: QPixmap = QPixmap()
        self._mipmaps: list[QPixmap] = []
        self._visual_rev: int = 0
        self._undo_stack: list[QImage] = []
        self._movie: QMovie | None = None
        self._is_animated: bool = False
        self._anim_playing: bool = False

        self._rotation: int = 0  # 0, 90, 180, 270 (used for animated frames)
        self._flip_h: bool = False
        self._flip_v: bool = False

        self._zoom: float = 1.0
        self._offset: QPointF = QPointF(0.0, 0.0)  # Pan offset from canvas center
        self._fit_mode: bool = True
        self._fill_auto_mode: bool = False
        self._smooth_zoom_enabled: bool = True
        self._target_zoom: float | None = None
        self._zoom_anchor: QPointF | None = None
        self._zoom_timer = QTimer(self)
        self._zoom_timer.setInterval(14)
        self._zoom_timer.timeout.connect(self._on_zoom_tick)
        self._is_video_mode: bool = False
        self._video_playing: bool = False
        self._strategy: str = WindowStrategy.SMART_FIT
        self._show_checkerboard: bool = True
        self._checker_tone: str = "soft"
        self._checker_size: int = 12
        self._bg_mode: str = "dark"
        self._custom_bg_color: str = "#202124"
        self._frosted_glass: bool = True
        self._backdrop_alpha: int = 216
        self._bg_color: QColor = QColor(10, 11, 14, 216)
        self._wheel_action: str = "zoom"
        self._pan_button: str = "both"  # "left", "middle", "both"

        self._dragging: bool = False
        self._drag_button: Qt.MouseButton = Qt.MouseButton.NoButton
        self._drag_last_pos: QPointF = QPointF()
        self._last_global_mouse: QPoint = QCursor.pos()

        # Interactive 8-handle crop state (coordinates in image pixels)
        self._cropping: bool = False
        self._crop_rect_img: QRectF = QRectF()
        self._crop_aspect_key: str = "free"
        self._crop_custom_ratio: tuple[float, float] = (5.0, 4.0)
        self._crop_ratio_flipped: bool = False
        self._crop_grid: bool = True
        self._crop_drag_mode: str = ""
        self._crop_drag_start_img: QPointF = QPointF()
        self._crop_drag_start_rect: QRectF = QRectF()

        self._ocr_boxes: list[OcrLineBox] = []
        self._ocr_chars: list[tuple[int, int, str, QRectF]] = []
        self._ocr_chars_by_line: dict[int, list[tuple[int, int, str, QRectF]]] = {}
        self._selected_char_ids: set[int] = set()
        self._text_selection_enabled: bool = True
        self._text_anchor: int | None = None
        self._text_dragging: bool = False
        self._hovered_ocr_idx: int = -1
        self._show_ocr_boxes: bool = False
        self._error_message: str = ""
        self._loading: bool = False

        # Checkerboard tile cache
        self._checker_brush = self._create_checker_brush(self._checker_tone, self._checker_size)

        # Welcome overlay
        self.welcome = EmptyWelcomeWidget(self)
        self._layout = QVBoxLayout(self)
        self._layout.setContentsMargins(0, 0, 0, 0)
        self._layout.addWidget(self.welcome)

    @staticmethod
    def _create_checker_brush(tone: str = "soft", cell_size: int = 12) -> QBrush:
        tones = {
            "soft": (QColor(242, 242, 244), QColor(222, 223, 227)),
            "graphite": (QColor(76, 78, 84), QColor(59, 61, 66)),
            "classic": (QColor(230, 230, 230), QColor(184, 184, 184)),
        }
        c_a, c_b = tones.get(tone, tones["soft"])
        s = cell_size if cell_size in (8, 12, 18) else 12
        tile = QPixmap(s * 2, s * 2)
        tile.fill(c_a)
        p = QPainter(tile)
        p.fillRect(0, 0, s, s, c_b)
        p.fillRect(s, s, s, s, c_b)
        p.end()
        return QBrush(tile)

    def has_image(self) -> bool:
        return (
            not self._base_qimage.isNull()
            or (self._is_video_mode and not self._video_qimage.isNull())
            or (self._movie is not None and self._movie.isValid())
        )

    def set_strategy(self, strategy: str) -> None:
        self._strategy = strategy

    def set_wheel_action(self, action: str) -> None:
        self._wheel_action = action

    def set_pan_button(self, mode: str) -> None:
        self._pan_button = mode if mode in ("left", "middle", "both") else "both"

    def set_smooth_zoom(self, enabled: bool) -> None:
        self._smooth_zoom_enabled = bool(enabled)
        if not self._smooth_zoom_enabled:
            self._stop_zoom_anim()

    def set_video_mode(self, enabled: bool) -> None:
        next_mode = bool(enabled)
        changed = self._is_video_mode != next_mode
        self._is_video_mode = next_mode
        if not self._is_video_mode:
            self._video_qimage = QImage()
            self._video_playing = False
        elif changed and self.has_image() and self._fit_mode:
            self.refit_if_auto()

    def set_video_playing(self, playing: bool) -> None:
        next_state = bool(playing)
        if self._video_playing != next_state:
            self._video_playing = next_state
            if not next_state and self._is_video_mode:
                self.update()

    def _stop_zoom_anim(self) -> None:
        self._zoom_timer.stop()
        self._target_zoom = None
        self._zoom_anchor = None

    def _on_zoom_tick(self) -> None:
        if not self.has_image() or self._target_zoom is None:
            self._stop_zoom_anim()
            return
        cur_z = max(self.MIN_ZOOM, self._zoom)
        tgt_z = max(self.MIN_ZOOM, min(self.MAX_ZOOM, self._target_zoom))
        cur_log = math.log(cur_z)
        tgt_log = math.log(tgt_z)
        anchor = self._zoom_anchor
        if abs(tgt_log - cur_log) < 0.0025:
            self.set_zoom(tgt_z, anchor=anchor)
            self._stop_zoom_anim()
        else:
            next_z = math.exp(cur_log + (tgt_log - cur_log) * 0.34)
            self.set_zoom(next_z, anchor=anchor)

    def _update_bg_color(self) -> None:
        if self._bg_mode == "light":
            self._bg_color = QColor("#EAECEF")
        elif self._bg_mode == "custom":
            c = QColor(self._custom_bg_color)
            self._bg_color = c if c.isValid() else QColor("#202124")
        else:
            alpha = max(140, min(255, int(self._backdrop_alpha))) if self._frosted_glass else 255
            self._bg_color = QColor(10, 11, 14, alpha)
        self._visual_rev += 1
        self.update()

    def set_canvas_background(self, mode: str, custom_hex: str = "#202124") -> None:
        self._bg_mode = mode if mode in ("dark", "light", "custom") else "dark"
        self._custom_bg_color = custom_hex or "#202124"
        self._update_bg_color()

    def set_canvas_backdrop_alpha(self, alpha: int, frosted: bool) -> None:
        self._backdrop_alpha = max(140, min(255, int(alpha)))
        self._frosted_glass = bool(frosted)
        self._update_bg_color()

    def get_canvas_background_color(self) -> QColor:
        return QColor(self._bg_color)

    def set_show_checkerboard(self, show: bool) -> None:
        self._show_checkerboard = show
        self.update()

    def set_checkerboard_style(self, show: bool, tone: str = "soft", size: int = 12) -> None:
        self._show_checkerboard = show
        tone_norm = tone if tone in ("soft", "graphite", "classic") else "soft"
        sz_norm = size if size in (8, 12, 18) else 12
        if tone_norm != self._checker_tone or sz_norm != self._checker_size:
            self._checker_tone = tone_norm
            self._checker_size = sz_norm
            self._checker_brush = self._create_checker_brush(tone_norm, sz_norm)
        self.update()

    def set_loading(self, loading: bool) -> None:
        self._loading = loading
        if loading:
            self._error_message = ""
            self.welcome.setVisible(False)
        self.update()

    def set_error(self, message: str) -> None:
        self._stop_zoom_anim()
        self._stop_movie()
        self._is_video_mode = False
        self._fill_auto_mode = False
        self._cropping = False
        self._undo_stack.clear()
        self._base_qimage = QImage()
        self._transformed_pixmap = QPixmap()
        self._mipmaps = []
        self._visual_rev += 1
        self._error_message = message
        self._loading = False
        self.welcome.setVisible(False)
        self.update()

    def clear_image(self) -> None:
        self._stop_zoom_anim()
        self._stop_movie()
        self._is_video_mode = False
        self._video_playing = False
        self._fill_auto_mode = False
        self._cropping = False
        self._undo_stack.clear()
        self._base_qimage = QImage()
        self._video_qimage = QImage()
        self._transformed_pixmap = QPixmap()
        self._mipmaps = []
        self._visual_rev += 1
        self.clear_ocr_boxes()
        self._error_message = ""
        self._loading = False
        self.welcome.setVisible(True)
        self.update()

    def set_image(
        self,
        qimg: QImage,
        path: str | None = None,
        is_animated: bool = False,
        apply_strategy: bool = True,
        build_mipmaps: bool = True,
    ) -> None:
        self._stop_zoom_anim()
        self._stop_movie()
        self._is_video_mode = False
        self._video_playing = False
        self._video_qimage = QImage()
        self._fill_auto_mode = False
        self._cropping = False
        self._crop_drag_mode = ""
        self._undo_stack.clear()
        self._loading = False
        self._error_message = ""
        self._rotation = 0
        self._flip_h = False
        self._flip_v = False
        self.clear_ocr_boxes()

        self._base_qimage = qimg
        self._last_global_mouse = QCursor.pos()
        self.welcome.setVisible(qimg.isNull())

        if is_animated and path:
            movie = QMovie(path)
            if movie.isValid() and movie.frameCount() > 1:
                est_bytes = qimg.width() * qimg.height() * 4 * movie.frameCount()
                movie.setCacheMode(
                    QMovie.CacheMode.CacheAll if est_bytes <= 128 * 1024 * 1024 else QMovie.CacheMode.CacheNone
                )
                self._movie = movie
                self._is_animated = True
                self._anim_playing = True
                movie.frameChanged.connect(self._on_movie_frame)
                movie.start()
                self.anim_state_changed.emit(True)
            else:
                self._is_animated = False
        else:
            self._is_animated = False

        self._rebuild_transformed_pixmap(build_mipmaps=build_mipmaps)
        if apply_strategy:
            self.apply_initial_zoom()
        self.update()

    def _stop_movie(self) -> None:
        if self._movie is not None:
            try:
                self._movie.stop()
                self._movie.frameChanged.disconnect(self._on_movie_frame)
            except Exception:
                pass
            self._movie.deleteLater()
            self._movie = None
        self._is_animated = False
        self._anim_playing = False

    def _on_movie_frame(self, frame_no: int) -> None:
        if self._movie is None:
            return
        cur = self._movie.currentImage()
        if not cur.isNull():
            self._base_qimage = cur
            self._rebuild_transformed_pixmap(build_mipmaps=False)
            self.anim_frame_changed.emit(frame_no, max(1, self._movie.frameCount()))
            self.update()

    def is_animated(self) -> bool:
        return self._is_animated and self._movie is not None

    def is_anim_playing(self) -> bool:
        return self._anim_playing

    def toggle_anim_play(self) -> None:
        if not self._movie:
            return
        if self._anim_playing:
            self._movie.setPaused(True)
            self._anim_playing = False
        else:
            self._movie.setPaused(False)
            self._anim_playing = True
        self.anim_state_changed.emit(self._anim_playing)

    def step_anim_frame(self, delta: int) -> None:
        if not self._movie:
            return
        total = max(1, self._movie.frameCount())
        self._movie.setPaused(True)
        self._anim_playing = False
        self.anim_state_changed.emit(False)
        nxt = (self._movie.currentFrameNumber() + delta) % total
        self._movie.jumpToFrame(nxt)

    def seek_anim_frame(self, frame: int) -> None:
        if not self._movie:
            return
        self._movie.jumpToFrame(max(0, min(frame, self._movie.frameCount() - 1)))

    def set_anim_speed(self, percent: int) -> None:
        if self._movie:
            self._movie.setSpeed(percent)

    def get_current_transformed_qimage(self) -> QImage:
        """Return the currently displayed image with rotation and flips applied."""
        if self._base_qimage.isNull():
            return QImage()
        if self._rotation == 0 and not self._flip_h and not self._flip_v:
            return self._base_qimage.copy()
        tr = QTransform()
        if self._flip_h or self._flip_v:
            tr.scale(-1.0 if self._flip_h else 1.0, -1.0 if self._flip_v else 1.0)
        if self._rotation:
            tr.rotate(self._rotation)
        return self._base_qimage.transformed(tr, Qt.TransformationMode.SmoothTransformation)

    def _rebuild_transformed_pixmap(self, build_mipmaps: bool = True) -> None:
        if self._base_qimage.isNull():
            self._transformed_pixmap = QPixmap()
            self._mipmaps = []
            self._visual_rev += 1
            return

        if self._rotation == 0 and not self._flip_h and not self._flip_v:
            qimg = self._base_qimage
        else:
            qimg = self.get_current_transformed_qimage()

        self._transformed_pixmap = QPixmap.fromImage(qimg)
        self._mipmaps = []
        if build_mipmaps and not self._is_video_mode and not self._is_animated:
            w, h = qimg.width(), qimg.height()
            if max(w, h) >= 640:
                cur = qimg
                while max(cur.width(), cur.height()) >= 640 and len(self._mipmaps) < 3:
                    nw = max(1, cur.width() // 2)
                    nh = max(1, cur.height() // 2)
                    cur = cur.scaled(nw, nh, Qt.AspectRatioMode.IgnoreAspectRatio, Qt.TransformationMode.SmoothTransformation)
                    self._mipmaps.append(QPixmap.fromImage(cur))
        self._visual_rev += 1

    def image_size(self) -> QSize:
        if self._is_video_mode and not self._video_qimage.isNull():
            return self._video_qimage.size()
        if self._transformed_pixmap.isNull():
            return QSize(0, 0)
        return self._transformed_pixmap.size()

    def _push_undo(self, snapshot: QImage | None = None) -> None:
        img = snapshot if snapshot is not None else self.get_current_transformed_qimage()
        if img.isNull():
            return
        self._undo_stack.append(img.copy())
        budget = 256 * 1024 * 1024
        while len(self._undo_stack) > self.MAX_UNDO_STEPS or (
            len(self._undo_stack) > 1 and sum(im.sizeInBytes() for im in self._undo_stack) > budget
        ):
            self._undo_stack.pop(0)

    def can_undo(self) -> bool:
        return len(self._undo_stack) > 0

    def undo_edit(self) -> bool:
        if not self._undo_stack:
            return False
        prev = self._undo_stack.pop()
        if self._cropping:
            self._cropping = False
            self._crop_drag_mode = ""
        self._base_qimage = prev
        self._rotation = 0
        self._flip_h = False
        self._flip_v = False
        self.clear_ocr_boxes()
        self._rebuild_transformed_pixmap()
        if self._fit_mode:
            self.fit_to_window()
        else:
            self._clamp_offset()
        self.image_edited.emit()
        self.update()
        return True

    def _apply_baked_transform(self, tr: QTransform, refit: bool = False) -> None:
        if not self.has_image():
            return
        if self._cropping:
            self.cancel_crop()
        if self.is_animated():
            return
        cur = self.get_current_transformed_qimage()
        self._push_undo(cur)
        self._base_qimage = cur.transformed(tr, Qt.TransformationMode.SmoothTransformation)
        self._rotation = 0
        self._flip_h = False
        self._flip_v = False
        self.clear_ocr_boxes()
        self._rebuild_transformed_pixmap()
        if refit and self._fit_mode:
            self.fit_to_window()
        self.image_edited.emit()
        self.update()

    def set_video_frame(self, qimg: QImage, reset_view: bool = False) -> None:
        """Update canvas directly with a decoded QImage video frame (zero QPixmap upload copy per frame)."""
        if qimg.isNull():
            return
        had_img = self.has_image()
        prev_sz = self.image_size()
        prev_rect = self._image_rect()
        self._is_video_mode = True
        self._loading = False
        self._error_message = ""
        self._base_qimage = qimg
        if not self._transformed_pixmap.isNull():
            self._transformed_pixmap = QPixmap()
            self._mipmaps = []
        if self._rotation == 0 and not self._flip_h and not self._flip_v:
            self._video_qimage = qimg
        else:
            self._video_qimage = self.get_current_transformed_qimage()
        self.welcome.setVisible(False)
        new_sz = self.image_size()
        if not had_img or new_sz != prev_sz:
            self._visual_rev += 1
        if reset_view or not had_img:
            self.apply_initial_zoom()
        elif new_sz != prev_sz:
            if self._fit_mode:
                self.refit_if_auto()
            elif prev_sz.width() > 0 and new_sz.width() > 0:
                self._zoom = max(
                    self.MIN_ZOOM,
                    min(self.MAX_ZOOM, self._zoom * (prev_sz.width() / float(new_sz.width()))),
                )
                self._clamp_offset()
                self.zoom_changed.emit(self._zoom)
                self.update()
            else:
                self._clamp_offset()
                self.update()
        else:
            self._clamp_offset()
            cur_rect = self._image_rect()
            if cur_rect == prev_rect:
                self.update(cur_rect.toAlignedRect().adjusted(-2, -2, 2, 2))
            else:
                self.update()

    def _refresh_video_transform(self, refit: bool = False) -> None:
        if not self._base_qimage.isNull():
            self._video_qimage = (
                self._base_qimage
                if (self._rotation == 0 and not self._flip_h and not self._flip_v)
                else self.get_current_transformed_qimage()
            )
            self._visual_rev += 1
            if refit and self._fit_mode:
                self.fit_to_window()
            else:
                self._clamp_offset()
            self.update()

    def rotate_cw(self) -> None:
        if not self.has_image():
            return
        if self._is_video_mode:
            self._rotation = (self._rotation + 90) % 360
            self._refresh_video_transform(refit=True)
            return
        if self.is_animated():
            self._rotation = (self._rotation + 90) % 360
            self._rebuild_transformed_pixmap()
            if self._fit_mode:
                self.fit_to_window()
            self.update()
            return
        self._apply_baked_transform(QTransform().rotate(90), refit=True)

    def rotate_ccw(self) -> None:
        if not self.has_image():
            return
        if self._is_video_mode:
            self._rotation = (self._rotation - 90) % 360
            self._refresh_video_transform(refit=True)
            return
        if self.is_animated():
            self._rotation = (self._rotation - 90) % 360
            self._rebuild_transformed_pixmap()
            if self._fit_mode:
                self.fit_to_window()
            self.update()
            return
        self._apply_baked_transform(QTransform().rotate(-90), refit=True)

    def flip_horizontal(self) -> None:
        if not self.has_image():
            return
        if self._is_video_mode:
            self._flip_h = not self._flip_h
            self._refresh_video_transform(refit=False)
            return
        if self.is_animated():
            self._flip_h = not self._flip_h
            self._rebuild_transformed_pixmap()
            self.update()
            return
        self._apply_baked_transform(QTransform().scale(-1.0, 1.0), refit=False)

    def flip_vertical(self) -> None:
        if not self.has_image():
            return
        if self._is_video_mode:
            self._flip_v = not self._flip_v
            self._refresh_video_transform(refit=False)
            return
        if self.is_animated():
            self._flip_v = not self._flip_v
            self._rebuild_transformed_pixmap()
            self.update()
            return
        self._apply_baked_transform(QTransform().scale(1.0, -1.0), refit=False)

    # ------------------------------------------------------------------
    # Interactive 8-Handle Crop & Transparent Border Trim
    # ------------------------------------------------------------------
    def is_cropping(self) -> bool:
        return self._cropping

    def start_crop(self) -> bool:
        if not self.has_image():
            return False
        self._stop_zoom_anim()
        sz = self.image_size()
        if sz.isEmpty():
            return False
        self._cropping = True
        self._crop_drag_mode = ""
        self._crop_aspect_key = "free"
        self._crop_ratio_flipped = False
        self._crop_rect_img = QRectF(0.0, 0.0, float(sz.width()), float(sz.height()))
        self.crop_rect_changed.emit(sz.width(), sz.height())
        self.update()
        return True

    def cancel_crop(self) -> None:
        if not self._cropping:
            return
        self._cropping = False
        self._crop_drag_mode = ""
        self.setCursor(Qt.CursorShape.OpenHandCursor if self._can_pan() else Qt.CursorShape.ArrowCursor)
        self.update()

    def _effective_crop_ratio(self, shift_held: bool = False) -> float | None:
        sz = self.image_size()
        if sz.isEmpty():
            return None
        ratio: float | None = None
        if self._crop_aspect_key == "free":
            ratio = 1.0 if shift_held else None
        elif self._crop_aspect_key == "original":
            ratio = sz.width() / max(1.0, float(sz.height()))
        elif self._crop_aspect_key == "custom":
            cw, ch = self._crop_custom_ratio
            ratio = max(0.01, cw / max(0.01, ch))
        else:
            for k, _lbl, r in CROP_ASPECT_PRESETS:
                if k == self._crop_aspect_key:
                    ratio = r
                    break
        if ratio and ratio > 0 and self._crop_ratio_flipped:
            ratio = 1.0 / ratio
        return ratio

    def _emit_crop_rect(self) -> None:
        self.crop_rect_changed.emit(
            max(1, int(round(self._crop_rect_img.width()))),
            max(1, int(round(self._crop_rect_img.height()))),
        )

    def reset_crop_selection(self) -> None:
        if not self._cropping or not self.has_image():
            return
        sz = self.image_size()
        full = QRectF(0.0, 0.0, float(sz.width()), float(sz.height()))
        self._crop_rect_img = fit_rect_to_ratio(full, self._effective_crop_ratio(), sz.width(), sz.height())
        self._emit_crop_rect()
        self.update()

    def set_crop_grid(self, show: bool) -> None:
        self._crop_grid = show
        self.update()

    def set_crop_aspect(self, key: str, cw: float = 1.0, ch: float = 1.0) -> None:
        if not self.has_image():
            return
        self._crop_aspect_key = key
        self._crop_custom_ratio = (max(1.0, cw), max(1.0, ch))
        self._crop_ratio_flipped = False
        sz = self.image_size()
        self._crop_rect_img = fit_rect_to_ratio(
            self._crop_rect_img, self._effective_crop_ratio(), sz.width(), sz.height()
        )
        self._emit_crop_rect()
        self.update()

    def flip_crop_aspect(self) -> None:
        if not self._cropping or not self.has_image():
            return
        sz = self.image_size()
        if self._crop_aspect_key == "free":
            c = self._crop_rect_img.center()
            swapped = QRectF(
                c.x() - self._crop_rect_img.height() / 2.0,
                c.y() - self._crop_rect_img.width() / 2.0,
                self._crop_rect_img.height(),
                self._crop_rect_img.width(),
            )
            self._crop_rect_img = clamp_crop_rect(swapped, sz.width(), sz.height())
        else:
            self._crop_ratio_flipped = not self._crop_ratio_flipped
            self._crop_rect_img = fit_rect_to_ratio(
                self._crop_rect_img, self._effective_crop_ratio(), sz.width(), sz.height()
            )
        self._emit_crop_rect()
        self.update()

    def set_crop_dimensions(self, w: int, h: int, driving_w: bool = True) -> None:
        if not self._cropping or not self.has_image():
            return
        sz = self.image_size()
        ratio = self._effective_crop_ratio()
        tw, th = float(max(1, w)), float(max(1, h))
        if ratio and ratio > 0:
            if driving_w:
                tw = min(tw, float(sz.width()), float(sz.height()) * ratio)
                th = max(1.0, round(tw / ratio))
            else:
                th = min(th, float(sz.height()), float(sz.width()) / ratio)
                tw = max(1.0, round(th * ratio))
        c = self._crop_rect_img.center()
        self._crop_rect_img = clamp_crop_rect(
            QRectF(c.x() - tw / 2.0, c.y() - th / 2.0, tw, th), sz.width(), sz.height()
        )
        self._emit_crop_rect()
        self.update()

    def trim_transparent(self, padding: int = 0) -> str:
        if not self.has_image():
            return "当前没有图片"
        rect, notice = trim_transparent_bounds(self.get_current_transformed_qimage(), padding)
        if rect is not None:
            self._crop_aspect_key = "free"
            self._crop_ratio_flipped = False
            self._crop_rect_img = QRectF(rect)
            self._emit_crop_rect()
            self.update()
        return notice

    def nudge_crop(self, dx: int, dy: int) -> None:
        if not self._cropping or not self.has_image():
            return
        sz = self.image_size()
        moved = self._crop_rect_img.translated(float(dx), float(dy))
        self._crop_rect_img = clamp_crop_rect(moved, sz.width(), sz.height())
        self._emit_crop_rect()
        self.update()

    def commit_crop(self) -> bool:
        if not self._cropping or not self.has_image():
            return False
        cur = self.get_current_transformed_qimage()
        if cur.isNull():
            return False
        clamped = clamp_crop_rect(self._crop_rect_img, cur.width(), cur.height())
        rx = int(round(clamped.x()))
        ry = int(round(clamped.y()))
        rw = max(1, min(cur.width() - rx, int(round(clamped.width()))))
        rh = max(1, min(cur.height() - ry, int(round(clamped.height()))))
        if rw <= 0 or rh <= 0:
            return False
        self._push_undo(cur)
        if self.is_animated():
            self._stop_movie()
        self._base_qimage = cur.copy(rx, ry, rw, rh)
        self._rotation = 0
        self._flip_h = False
        self._flip_v = False
        self.clear_ocr_boxes()
        self._cropping = False
        self._crop_drag_mode = ""
        self._rebuild_transformed_pixmap()
        self.apply_initial_zoom()
        self.image_edited.emit()
        self.update()
        return True

    def _canvas_to_img(self, pos: QPointF) -> QPointF:
        target = self._image_rect()
        if target.isEmpty() or self._zoom <= 0:
            return QPointF(0.0, 0.0)
        return QPointF(
            (pos.x() - target.left()) / self._zoom,
            (pos.y() - target.top()) / self._zoom,
        )

    def _crop_rect_canvas(self) -> QRectF:
        target = self._image_rect()
        r = self._crop_rect_img
        return QRectF(
            target.left() + r.x() * self._zoom,
            target.top() + r.y() * self._zoom,
            r.width() * self._zoom,
            r.height() * self._zoom,
        )

    def _crop_handle_points(self, rc: QRectF) -> dict[str, QPointF]:
        cx, cy = rc.center().x(), rc.center().y()
        return {
            "nw": rc.topLeft(),
            "n": QPointF(cx, rc.top()),
            "ne": rc.topRight(),
            "e": QPointF(rc.right(), cy),
            "se": rc.bottomRight(),
            "s": QPointF(cx, rc.bottom()),
            "sw": rc.bottomLeft(),
            "w": QPointF(rc.left(), cy),
        }

    def _hit_test_crop_handle(self, pos: QPointF) -> str:
        rc = self._crop_rect_canvas()
        for name, pt in self._crop_handle_points(rc).items():
            if abs(pos.x() - pt.x()) <= 9.0 and abs(pos.y() - pt.y()) <= 9.0:
                return name
        return ""

    @staticmethod
    def _cursor_for_crop_handle(handle: str) -> Qt.CursorShape:
        if handle in ("nw", "se"):
            return Qt.CursorShape.SizeFDiagCursor
        if handle in ("ne", "sw"):
            return Qt.CursorShape.SizeBDiagCursor
        if handle in ("n", "s"):
            return Qt.CursorShape.SizeVerCursor
        if handle in ("e", "w"):
            return Qt.CursorShape.SizeHorCursor
        return Qt.CursorShape.CrossCursor

    def set_ocr_boxes(self, boxes: list[OcrLineBox], visible: bool = False) -> None:
        self._ocr_boxes = list(boxes)
        self._ocr_chars = build_ocr_char_boxes(self._ocr_boxes)
        self._ocr_chars_by_line = {}
        for item in self._ocr_chars:
            self._ocr_chars_by_line.setdefault(item[1], []).append(item)
        self._selected_char_ids.clear()
        self._text_anchor = None
        self._text_dragging = False
        self._show_ocr_boxes = bool(visible)
        self._hovered_ocr_idx = -1
        self.update()

    def clear_ocr_boxes(self) -> None:
        self._ocr_boxes = []
        self._ocr_chars = []
        self._ocr_chars_by_line = {}
        self._selected_char_ids.clear()
        self._text_anchor = None
        self._text_dragging = False
        self._show_ocr_boxes = False
        self._hovered_ocr_idx = -1
        self.update()

    def has_ocr_text(self) -> bool:
        return bool(self._ocr_boxes)

    def all_ocr_text(self) -> str:
        return "\n".join(b.text for b in self._ocr_boxes if b.text)

    def selected_ocr_text(self) -> str:
        if not self._selected_char_ids or not self._ocr_chars_by_line:
            return ""
        parts: list[str] = []
        for line_idx in sorted(self._ocr_chars_by_line.keys()):
            line_txt = "".join(ch for cid, _li, ch, _r in self._ocr_chars_by_line[line_idx] if cid in self._selected_char_ids)
            if line_txt:
                parts.append(line_txt)
        return "\n".join(parts)

    def select_all_ocr_text(self) -> bool:
        if not self._ocr_chars or self._cropping or not self._text_selection_enabled:
            return False
        self._selected_char_ids = {cid for cid, _li, _ch, _r in self._ocr_chars}
        self.text_selection_changed.emit(self.selected_ocr_text())
        self.update()
        return True

    def clear_ocr_selection(self) -> None:
        if not self._selected_char_ids and self._text_anchor is None:
            return
        self._selected_char_ids.clear()
        self._text_anchor = None
        self._text_dragging = False
        self.text_selection_changed.emit("")
        self.update()

    def _ocr_img_to_canvas(self, rect: QRectF) -> QRectF:
        target = self._image_rect()
        return QRectF(
            target.left() + rect.x() * self._zoom,
            target.top() + rect.y() * self._zoom,
            rect.width() * self._zoom,
            rect.height() * self._zoom,
        )

    def _hit_test_ocr_line(self, pos: QPointF, nearest: bool = False) -> int:
        if not self._ocr_boxes or self._cropping or not self._text_selection_enabled or self._is_video_mode:
            return -1
        for idx, box in enumerate(self._ocr_boxes):
            if self._ocr_img_to_canvas(box.rect).adjusted(-3, -3, 3, 3).contains(pos):
                return idx
        if not nearest:
            return -1
        best_idx = -1
        best_dist = float("inf")
        for idx, box in enumerate(self._ocr_boxes):
            r = self._ocr_img_to_canvas(box.rect)
            dy = max(r.top() - pos.y(), pos.y() - r.bottom(), 0.0)
            dx = max(r.left() - pos.x(), pos.x() - r.right(), 0.0)
            dist = dy * 4.0 + dx
            if dist < best_dist:
                best_dist = dist
                best_idx = idx
        return best_idx

    def _ocr_caret_at(self, pos: QPointF, line_idx: int) -> int | None:
        chars = self._ocr_chars_by_line.get(line_idx)
        if not chars:
            return None
        for cid, _li, _ch, rect in chars:
            cr = self._ocr_img_to_canvas(rect)
            if pos.x() < cr.center().x():
                return cid
        return chars[-1][0] + 1

    def ocr_line_text_at(self, pos: QPointF) -> str:
        idx = self._hit_test_ocr_line(pos)
        if 0 <= idx < len(self._ocr_boxes):
            return self._ocr_boxes[idx].text
        return ""

    def get_zoom(self) -> float:
        return self._zoom

    def _compute_fit_zoom(self, margin: int | None = None) -> float:
        sz = self.image_size()
        if sz.isEmpty():
            return 1.0
        if margin is None:
            win = self.window()
            margin = 0 if (win is not None and win.isFullScreen()) else 16
        avail_w = max(64, self.width() - margin * 2)
        avail_h = max(64, self.height() - margin * 2)
        return min(avail_w / sz.width(), avail_h / sz.height())

    def _compute_fill_zoom(self) -> float:
        sz = self.image_size()
        if sz.isEmpty():
            return 1.0
        return max(self.width() / sz.width(), self.height() / sz.height())

    def _compute_auto_zoom(self) -> float:
        if self._fill_auto_mode:
            return self._compute_fill_zoom()
        fit_z = self._compute_fit_zoom()
        if self._strategy == WindowStrategy.SMART_FIT and not self._is_video_mode:
            return min(1.0, fit_z)
        return fit_z

    def refit_if_auto(self) -> None:
        if not self.has_image() or not self._fit_mode:
            return
        self._zoom = self._compute_auto_zoom()
        self._offset = QPointF(0.0, 0.0)
        self.zoom_changed.emit(self._zoom)
        self.update()

    def apply_initial_zoom(self) -> None:
        if not self.has_image():
            return
        self._stop_zoom_anim()
        self._offset = QPointF(0.0, 0.0)
        if self._strategy == WindowStrategy.ACTUAL_SIZE:
            self._zoom = 1.0
            self._fit_mode = False
            self._fill_auto_mode = False
        elif self._strategy == WindowStrategy.FILL_WINDOW:
            self._fit_mode = True
            self._fill_auto_mode = True
            self._zoom = self._compute_fill_zoom()
        else:
            # SMART_FIT, FIT_WINDOW, or ADAPT_WINDOW (videos always scale to fit viewport)
            self._fit_mode = True
            self._fill_auto_mode = False
            self._zoom = self._compute_auto_zoom()
        self.zoom_changed.emit(self._zoom)
        self.update()

    def fit_to_window(self) -> None:
        if not self.has_image():
            return
        self._stop_zoom_anim()
        self._fit_mode = True
        self._fill_auto_mode = False
        self._zoom = self._compute_fit_zoom()
        self._offset = QPointF(0.0, 0.0)
        self.zoom_changed.emit(self._zoom)
        self.update()

    def set_actual_size(self, anchor: QPointF | None = None) -> None:
        if not self.has_image():
            return
        self._stop_zoom_anim()
        self.set_zoom(1.0, anchor=anchor)

    def toggle_fit_or_actual(self, anchor: QPointF | None = None) -> float:
        if not self.has_image():
            return self._zoom
        if abs(self._zoom - 1.0) < 0.02:
            fit_z = self._compute_fit_zoom()
            if self._fit_mode and abs(fit_z - 1.0) < 0.08:
                self.set_zoom(2.0, anchor=anchor)
            else:
                self.fit_to_window()
        else:
            self.set_actual_size(anchor=anchor)
        return self._zoom

    def smart_zoom_toggle(self, anchor: QPointF | None = None) -> float:
        """Zoom in around cursor (to 1:1 for large scaled-down photos, or 200% for 1:1 images), or reset to fit."""
        if not self.has_image():
            return self._zoom
        if not self._fit_mode:
            self.apply_initial_zoom()
            return self._zoom
        if self._zoom < 0.85:
            self.set_zoom(1.0, anchor=anchor)
        else:
            self.set_zoom(min(self.MAX_ZOOM, self._zoom * 2.0), anchor=anchor)
        return self._zoom

    def zoom_by(self, factor: float, anchor: QPointF | None = None) -> None:
        if not self.has_image():
            return
        target = max(self.MIN_ZOOM, min(self.MAX_ZOOM, self._zoom * factor))
        self.set_zoom(target, anchor=anchor)

    def set_zoom(self, new_zoom: float, anchor: QPointF | None = None) -> None:
        if not self.has_image():
            return
        new_zoom = max(self.MIN_ZOOM, min(self.MAX_ZOOM, new_zoom))
        old_zoom = self._zoom
        if abs(new_zoom - old_zoom) < 1e-5:
            return

        if anchor is None:
            anchor = QPointF(self.width() / 2.0, self.height() / 2.0)

        center = QPointF(self.width() / 2.0, self.height() / 2.0)
        # Keep the image pixel under `anchor` stationary while zooming
        rel = anchor - center - self._offset
        scale_ratio = new_zoom / old_zoom
        self._offset = anchor - center - rel * scale_ratio

        self._zoom = new_zoom
        self._fit_mode = False
        self._fill_auto_mode = False
        self._clamp_offset()
        self._visual_rev += 1
        self.zoom_changed.emit(self._zoom)
        self.update()

    def _image_rect(self) -> QRectF:
        sz = self.image_size()
        if sz.isEmpty():
            return QRectF()
        w = sz.width() * self._zoom
        h = sz.height() * self._zoom
        cx = self.width() / 2.0 + self._offset.x()
        cy = self.height() / 2.0 + self._offset.y()
        return QRectF(cx - w / 2.0, cy - h / 2.0, w, h)

    def _clamp_offset(self) -> None:
        sz = self.image_size()
        if sz.isEmpty():
            return
        w = sz.width() * self._zoom
        h = sz.height() * self._zoom
        # Strictly continuous boundary clamp (eliminates the +/-40px viewport-crossing jump)
        max_x = max(0.0, (w - self.width()) / 2.0)
        max_y = max(0.0, (h - self.height()) / 2.0)
        self._offset.setX(max(-max_x, min(max_x, self._offset.x())))
        self._offset.setY(max(-max_y, min(max_y, self._offset.y())))

    def _can_pan(self) -> bool:
        sz = self.image_size()
        if sz.isEmpty():
            return False
        return (sz.width() * self._zoom > self.width() + 2) or (
            sz.height() * self._zoom > self.height() + 2
        )

    def resizeEvent(self, event) -> None:
        super().resizeEvent(event)
        self._stop_zoom_anim()
        if self.has_image():
            if self._fit_mode:
                self._zoom = self._compute_auto_zoom()
                self._offset = QPointF(0.0, 0.0)
                self.zoom_changed.emit(self._zoom)
            else:
                self._clamp_offset()
            self.update()

    def paintEvent(self, event) -> None:
        painter = QPainter(self)
        painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)

        if not self.welcome.isVisible():
            if self._is_video_mode:
                painter.setCompositionMode(QPainter.CompositionMode.CompositionMode_Source)
                painter.fillRect(event.rect(), QColor(self._bg_color.red(), self._bg_color.green(), self._bg_color.blue(), 255))
                painter.setCompositionMode(QPainter.CompositionMode.CompositionMode_SourceOver)
            else:
                painter.fillRect(self.rect(), self._bg_color)

        if self._error_message:
            painter.setPen(QColor(235, 110, 110))
            painter.setFont(QFont("Microsoft YaHei UI", 13))
            painter.drawText(self.rect(), Qt.AlignmentFlag.AlignCenter, self._error_message)
            return

        if self._loading and not self.has_image():
            painter.setPen(QColor(180, 186, 198))
            painter.setFont(QFont("Microsoft YaHei UI", 12))
            painter.drawText(self.rect(), Qt.AlignmentFlag.AlignCenter, "正在解码图片…")
            return

        use_video_qimg = self._is_video_mode and not self._video_qimage.isNull()
        if not use_video_qimg and self._transformed_pixmap.isNull():
            return

        target = self._image_rect()

        # Checkerboard clipped strictly behind transparent image bounds
        if not use_video_qimg and self._show_checkerboard and self._base_qimage.hasAlphaChannel():
            painter.save()
            painter.setClipRect(target)
            painter.fillRect(target, self._checker_brush)
            painter.restore()

        # Crisp mipmapped anti-aliasing for zoomed-out images; nearest-neighbor at >= 500% zoom
        smooth = self._zoom < 5.0
        if use_video_qimg:
            if self._video_playing and self._video_qimage.width() > 1920 and self._zoom < 1.0:
                smooth = False
            painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, smooth)
            painter.drawImage(target, self._video_qimage)
        else:
            painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, smooth)
            src_pm = self._transformed_pixmap
            if smooth and self._mipmaps:
                phys_w = target.width() * max(1.0, self.devicePixelRatioF())
                for mip in reversed(self._mipmaps):
                    if mip.width() >= phys_w * 0.95:
                        src_pm = mip
                        break
            painter.drawPixmap(target, src_pm, QRectF(src_pm.rect()))

        # Draw subtle pixel grid when zoomed >= 1000%
        if self._zoom >= 10.0:
            painter.save()
            painter.setClipRect(target)
            pen = QPen(QColor(255, 255, 255, 28), 0.0)
            pen.setCosmetic(True)
            painter.setPen(pen)
            step = self._zoom
            x = target.left()
            while x < target.right():
                painter.drawLine(QPointF(x, target.top()), QPointF(x, target.bottom()))
                x += step
            y = target.top()
            while y < target.bottom():
                painter.drawLine(QPointF(target.left(), y), QPointF(target.right(), y))
                y += step
            painter.restore()

        # Draw interactive 8-handle Crop Overlay
        if self._cropping:
            painter.save()
            rc = self._crop_rect_canvas()
            mask_path = QPainterPath()
            mask_path.addRect(target)
            hole = QPainterPath()
            hole.addRect(rc)
            painter.fillPath(mask_path.subtracted(hole), QColor(0, 0, 0, 148))

            # Dual-stroke high-contrast crop border (visible on white and black backgrounds)
            outer_pen = QPen(QColor(0, 0, 0, 185), 2.4)
            outer_pen.setJoinStyle(Qt.PenJoinStyle.MiterJoin)
            painter.setPen(outer_pen)
            painter.drawRect(rc)
            inner_pen = QPen(QColor(255, 255, 255, 242), 1.3)
            inner_pen.setJoinStyle(Qt.PenJoinStyle.MiterJoin)
            painter.setPen(inner_pen)
            painter.drawRect(rc)

            # Optional rule-of-thirds grid
            if self._crop_grid and rc.width() >= 24 and rc.height() >= 24:
                grid_pen = QPen(QColor(255, 255, 255, 118), 0.0)
                grid_pen.setCosmetic(True)
                painter.setPen(grid_pen)
                for i in (1, 2):
                    gx = rc.left() + rc.width() * i / 3.0
                    gy = rc.top() + rc.height() * i / 3.0
                    painter.drawLine(QPointF(gx, rc.top()), QPointF(gx, rc.bottom()))
                    painter.drawLine(QPointF(rc.left(), gy), QPointF(rc.right(), gy))

            # 8 crisp resize handles
            h_pen = QPen(QColor(10, 132, 255, 235), 1.5)
            h_pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
            painter.setPen(h_pen)
            painter.setBrush(QColor(255, 255, 255, 248))
            for pt in self._crop_handle_points(rc).values():
                painter.drawRoundedRect(QRectF(pt.x() - 4.5, pt.y() - 4.5, 9.0, 9.0), 2.2, 2.2)
            painter.restore()

        # Draw translucent highlight for inline selected text (no boxes when unselected)
        if not self._cropping and self._selected_char_ids and self._ocr_chars_by_line:
            painter.save()
            painter.setPen(Qt.PenStyle.NoPen)
            sel_color = QColor(10, 132, 255, 86)
            for line_chars in self._ocr_chars_by_line.values():
                run: QRectF | None = None
                for cid, _li, _ch, rect in line_chars:
                    if cid in self._selected_char_ids:
                        cr = self._ocr_img_to_canvas(rect)
                        run = cr if run is None else run.united(cr)
                    elif run is not None:
                        p = QPainterPath()
                        p.addRoundedRect(run.adjusted(0, -1, 0, 1), 2.0, 2.0)
                        painter.fillPath(p, sel_color)
                        run = None
                if run is not None:
                    p = QPainterPath()
                    p.addRoundedRect(run.adjusted(0, -1, 0, 1), 2.0, 2.0)
                    painter.fillPath(p, sel_color)
            painter.restore()

        # Draw permanent interactive OCR bounding boxes only when explicitly toggled in OCR panel
        if not self._cropping and self._show_ocr_boxes and self._ocr_boxes:
            painter.save()
            for idx, box in enumerate(self._ocr_boxes):
                r = self._ocr_img_to_canvas(box.rect)
                is_hover = idx == self._hovered_ocr_idx
                fill = QColor(10, 132, 255, 92 if is_hover else 42)
                border = QColor(56, 189, 248, 240 if is_hover else 170)
                path = QPainterPath()
                path.addRoundedRect(r.adjusted(-2, -2, 2, 2), 4, 4)
                painter.fillPath(path, fill)
                o_pen = QPen(border, 1.5 if is_hover else 1.0)
                o_pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
                painter.setPen(o_pen)
                painter.drawPath(path)
            painter.restore()

    def _hit_test_ocr(self, pos: QPointF) -> int:
        if not self._show_ocr_boxes or not self._ocr_boxes:
            return -1
        target = self._image_rect()
        for idx, box in enumerate(self._ocr_boxes):
            r = QRectF(
                target.left() + box.rect.x() * self._zoom,
                target.top() + box.rect.y() * self._zoom,
                box.rect.width() * self._zoom,
                box.rect.height() * self._zoom,
            ).adjusted(-3, -3, 3, 3)
            if r.contains(pos):
                return idx
        return -1

    def wheelEvent(self, event: QWheelEvent) -> None:
        if not self.has_image():
            return
        delta = event.angleDelta().y()
        if delta == 0:
            delta = event.angleDelta().x()
        if delta == 0:
            return

        mods = event.modifiers()
        # Ctrl+Wheel always zooms; otherwise respect user preference
        do_zoom = (self._wheel_action == "zoom") or bool(mods & Qt.KeyboardModifier.ControlModifier)
        if mods & Qt.KeyboardModifier.ShiftModifier:
            do_zoom = not do_zoom

        if do_zoom:
            steps = delta / 120.0
            factor = 1.15 ** steps
            if self._smooth_zoom_enabled:
                base = (
                    self._target_zoom
                    if (self._zoom_timer.isActive() and self._target_zoom is not None)
                    else self._zoom
                )
                self._target_zoom = max(self.MIN_ZOOM, min(self.MAX_ZOOM, base * factor))
                self._zoom_anchor = event.position()
                if not self._zoom_timer.isActive():
                    self._zoom_timer.start()
                    self._on_zoom_tick()
            else:
                self.zoom_by(factor, anchor=event.position())
        else:
            self.wheel_navigate.emit(-1 if delta > 0 else 1)
        event.accept()

    def mousePressEvent(self, event: QMouseEvent) -> None:
        btn = event.button()
        pos = event.position()

        # Middle mouse button (wheel press) pans zoomed image anytime — including during crop mode!
        if btn == Qt.MouseButton.MiddleButton:
            if self.has_image() and self._can_pan() and self._pan_button in ("middle", "both"):
                self._stop_zoom_anim()
                self._dragging = True
                self._drag_button = Qt.MouseButton.MiddleButton
                self._drag_last_pos = pos
                self.setCursor(Qt.CursorShape.ClosedHandCursor)
                event.accept()
            return

        if btn == Qt.MouseButton.LeftButton:
            if self._cropping and self.has_image():
                alt_held = bool(event.modifiers() & Qt.KeyboardModifier.AltModifier)
                handle = "" if alt_held else self._hit_test_crop_handle(pos)
                rc = self._crop_rect_canvas()
                sz = self.image_size()
                img_pt = self._canvas_to_img(pos)
                img_pt = QPointF(
                    max(0.0, min(float(sz.width()), img_pt.x())),
                    max(0.0, min(float(sz.height()), img_pt.y())),
                )
                self._crop_drag_start_img = img_pt
                self._crop_drag_start_rect = QRectF(self._crop_rect_img)
                if handle:
                    self._crop_drag_mode = handle
                    self.setCursor(self._cursor_for_crop_handle(handle))
                elif not alt_held and rc.contains(pos):
                    self._crop_drag_mode = "move"
                    self.setCursor(Qt.CursorShape.ClosedHandCursor)
                else:
                    self._crop_drag_mode = "new"
                    self._crop_rect_img = QRectF(img_pt.x(), img_pt.y(), 1.0, 1.0)
                    self._crop_drag_start_rect = QRectF(self._crop_rect_img)
                    self._emit_crop_rect()
                    self.setCursor(Qt.CursorShape.CrossCursor)
                    self.update()
                event.accept()
                return

            # Explicit OCR box click takes precedence only when boxes overlay is visible
            hit = self._hit_test_ocr(pos)
            if hit >= 0:
                self.ocr_box_clicked.emit(self._ocr_boxes[hit].text)
                return

            # Inline drag-to-select recognized text directly on the photo (default enabled)
            line_idx = self._hit_test_ocr_line(pos)
            if line_idx >= 0:
                caret = self._ocr_caret_at(pos, line_idx)
                if caret is not None:
                    if (event.modifiers() & Qt.KeyboardModifier.ShiftModifier) and self._text_anchor is not None:
                        lo, hi = min(self._text_anchor, caret), max(self._text_anchor, caret)
                        self._selected_char_ids = set(range(lo, hi))
                    else:
                        self._text_anchor = caret
                        self._selected_char_ids.clear()
                    self._text_dragging = True
                    self.text_selection_changed.emit(self.selected_ocr_text())
                    self.update()
                    event.accept()
                    return

            if self._selected_char_ids:
                self.clear_ocr_selection()

            alt_held = bool(event.modifiers() & Qt.KeyboardModifier.AltModifier)
            on_image = self.has_image() and self._image_rect().contains(pos)
            can_left_pan = self._pan_button in ("left", "both")
            if self.has_image() and can_left_pan and self._can_pan() and on_image and not alt_held:
                self._stop_zoom_anim()
                self._dragging = True
                self._drag_button = Qt.MouseButton.LeftButton
                self._drag_last_pos = pos
                self.setCursor(Qt.CursorShape.ClosedHandCursor)
            # Never move window by dragging the photo or canvas; only the top bar drags the window.
        elif btn == Qt.MouseButton.RightButton:
            if not self._cropping:
                self.context_menu_requested.emit(event.globalPosition().toPoint())
        elif btn == Qt.MouseButton.BackButton:
            self.wheel_navigate.emit(-1)
        elif btn == Qt.MouseButton.ForwardButton:
            self.wheel_navigate.emit(1)

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        pos = event.position()
        gpos = event.globalPosition().toPoint()
        if (gpos - self._last_global_mouse).manhattanLength() >= 2:
            self._last_global_mouse = gpos
            self.mouse_activity.emit(pos.toPoint())

        if self._dragging:
            delta = pos - self._drag_last_pos
            self._drag_last_pos = pos
            self._offset += delta
            self._clamp_offset()
            self.update()
            return

        if self._cropping and self.has_image():
            if self._crop_drag_mode and (event.buttons() & Qt.MouseButton.LeftButton):
                sz = self.image_size()
                cur_img = self._canvas_to_img(pos)
                dx = cur_img.x() - self._crop_drag_start_img.x()
                dy = cur_img.y() - self._crop_drag_start_img.y()
                shift_held = bool(event.modifiers() & Qt.KeyboardModifier.ShiftModifier)
                ratio = self._effective_crop_ratio(shift_held=shift_held)

                if self._crop_drag_mode == "move":
                    moved = self._crop_drag_start_rect.translated(dx, dy)
                    self._crop_rect_img = clamp_crop_rect(moved, sz.width(), sz.height())
                elif self._crop_drag_mode == "new":
                    x0, y0 = self._crop_drag_start_img.x(), self._crop_drag_start_img.y()
                    x1 = max(0.0, min(float(sz.width()), cur_img.x()))
                    y1 = max(0.0, min(float(sz.height()), cur_img.y()))
                    raw = QRectF(min(x0, x1), min(y0, y1), max(1.0, abs(x1 - x0)), max(1.0, abs(y1 - y0)))
                    if ratio and ratio > 0:
                        h_for_w = raw.width() / ratio
                        if raw.top() + h_for_w <= sz.height():
                            raw.setHeight(max(1.0, h_for_w))
                        else:
                            raw.setHeight(max(1.0, sz.height() - raw.top()))
                            raw.setWidth(max(1.0, raw.height() * ratio))
                    self._crop_rect_img = clamp_crop_rect(raw, sz.width(), sz.height())
                else:
                    self._crop_rect_img = resize_crop_handle(
                        self._crop_drag_start_rect,
                        self._crop_drag_mode,
                        dx,
                        dy,
                        sz.width(),
                        sz.height(),
                        ratio,
                    )
                self._emit_crop_rect()
                self.update()
                return

            # Hover cursor feedback inside crop mode
            alt_held = bool(event.modifiers() & Qt.KeyboardModifier.AltModifier)
            if alt_held:
                self.setCursor(Qt.CursorShape.CrossCursor)
            else:
                handle = self._hit_test_crop_handle(pos)
                if handle:
                    self.setCursor(self._cursor_for_crop_handle(handle))
                elif self._crop_rect_canvas().contains(pos):
                    self.setCursor(Qt.CursorShape.SizeAllCursor)
                else:
                    self.setCursor(Qt.CursorShape.CrossCursor)
            return

        if self._text_dragging and self._text_anchor is not None and (event.buttons() & Qt.MouseButton.LeftButton):
            line_idx = self._hit_test_ocr_line(pos, nearest=True)
            if line_idx >= 0:
                caret = self._ocr_caret_at(pos, line_idx)
                if caret is not None:
                    lo, hi = min(self._text_anchor, caret), max(self._text_anchor, caret)
                    self._selected_char_ids = set(range(lo, hi))
                    self.text_selection_changed.emit(self.selected_ocr_text())
                    self.update()
            return

        can_left_pan = self._pan_button in ("left", "both")
        if self._show_ocr_boxes and self._ocr_boxes:
            hit = self._hit_test_ocr(pos)
            if hit != self._hovered_ocr_idx:
                self._hovered_ocr_idx = hit
                self.setCursor(
                    Qt.CursorShape.PointingHandCursor
                    if hit >= 0
                    else (
                        Qt.CursorShape.OpenHandCursor
                        if (can_left_pan and self._can_pan())
                        else Qt.CursorShape.ArrowCursor
                    )
                )
                self.update()
            return

        if self._hit_test_ocr_line(pos) >= 0:
            self.setCursor(Qt.CursorShape.IBeamCursor)
        elif self.has_image() and can_left_pan and self._can_pan() and self._image_rect().contains(pos):
            self.setCursor(Qt.CursorShape.OpenHandCursor)
        else:
            self.setCursor(Qt.CursorShape.ArrowCursor)

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        btn = event.button()
        if btn == Qt.MouseButton.MiddleButton and self._dragging and self._drag_button == Qt.MouseButton.MiddleButton:
            self._dragging = False
            self._drag_button = Qt.MouseButton.NoButton
            if self._cropping:
                self.setCursor(Qt.CursorShape.CrossCursor)
            else:
                can_left_pan = self._pan_button in ("left", "both")
                self.setCursor(
                    Qt.CursorShape.OpenHandCursor if (can_left_pan and self._can_pan()) else Qt.CursorShape.ArrowCursor
                )
            return

        if btn == Qt.MouseButton.LeftButton:
            if self._text_dragging:
                self._text_dragging = False
                self.text_selection_changed.emit(self.selected_ocr_text())
                return
            if self._cropping and self._crop_drag_mode:
                self._crop_drag_mode = ""
                self.setCursor(
                    Qt.CursorShape.SizeAllCursor
                    if self._crop_rect_canvas().contains(event.position())
                    else Qt.CursorShape.CrossCursor
                )
                return
            if self._dragging and self._drag_button == Qt.MouseButton.LeftButton:
                self._dragging = False
                self._drag_button = Qt.MouseButton.NoButton
                can_left_pan = self._pan_button in ("left", "both")
                self.setCursor(
                    Qt.CursorShape.OpenHandCursor if (can_left_pan and self._can_pan()) else Qt.CursorShape.ArrowCursor
                )

    def mouseDoubleClickEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            if self._cropping:
                return
            self._dragging = False
            line_idx = self._hit_test_ocr_line(event.position())
            if line_idx >= 0 and line_idx in self._ocr_chars_by_line:
                self._text_dragging = False
                self._selected_char_ids = {cid for cid, _li, _ch, _r in self._ocr_chars_by_line[line_idx]}
                self._text_anchor = self._ocr_chars_by_line[line_idx][0][0]
                self.text_selection_changed.emit(self.selected_ocr_text())
                self.update()
                event.accept()
                return
            if self.has_image():
                self.image_double_clicked.emit(event.position(), event.modifiers())
