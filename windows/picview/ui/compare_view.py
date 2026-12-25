"""A/B image & video comparison workspace (side-by-side and overlay curtain slider)."""

from __future__ import annotations

import math
import os
from dataclasses import dataclass

from PySide6.QtCore import QPointF, QRectF, QSize, Qt, QTimer, QUrl, Signal
from PySide6.QtGui import QColor, QFont, QImage, QMouseEvent, QPainter, QPen, QWheelEvent
from PySide6.QtWidgets import (
    QComboBox,
    QFileDialog,
    QHBoxLayout,
    QLabel,
    QSlider,
    QVBoxLayout,
    QWidget,
)

from ..core.folder_scanner import is_video_file
from ..core.image_loader import ImageCacheManager, load_image_sync
from ..core.media_engine import probe_video
from .filmstrip import FilmstripBar
from .theme import SmoothButton, paint_frosted_panel


def _clamp_aspect(aspect: float) -> float:
    if not math.isfinite(aspect) or aspect <= 0.0:
        return 4.0 / 3.0
    return min(2.4, max(0.45, float(aspect)))


def compute_compare_window_rect(
    base_rect: tuple[int, int, int, int],
    avail_rect: tuple[int, int, int, int],
    min_w: int,
    min_h: int,
    mode: str,
    aspect_a: float,
    aspect_b: float,
    chrome_h: int,
) -> tuple[int, int, int, int]:
    """Compute restrained adaptive (x, y, w, h) rect anchored to the pre-compare single-view window."""
    bx0, by0, bw0, bh0 = base_rect
    ax, ay, aw, ah = avail_rect
    a = _clamp_aspect(aspect_a)
    b = _clamp_aspect(aspect_b)
    safe_chrome = max(0, int(chrome_h))
    max_total_h = max(min_h, int(round(ah * 0.82)))
    max_canvas_h = max(220.0, float(max_total_h - safe_chrome))
    base_canvas_h = max(400.0, min(ah * 0.78 - safe_chrome, float(bh0 - safe_chrome)))

    if mode == "side_by_side":
        max_w = min(aw * 0.86, max(bw0 * 1.65, 1360.0))
    else:
        max_w = min(aw * 0.80, max(bw0 * 1.15, 1120.0))
    max_canvas_w = max(240.0, max_w)

    target_aspect = (a + b) if mode == "side_by_side" else max(a, b)
    canvas_h = min(base_canvas_h, max_canvas_h)
    canvas_w = canvas_h * target_aspect
    if canvas_w > max_canvas_w:
        canvas_w = max_canvas_w
        canvas_h = canvas_w / target_aspect
    if canvas_h > max_canvas_h:
        canvas_h = max_canvas_h
        canvas_w = canvas_h * target_aspect

    target_w = min(aw, max(min_w, int(round(canvas_w))))
    target_h = min(ah, max(min_h, int(round(canvas_h + safe_chrome))))
    center_x = bx0 + bw0 * 0.5
    center_y = by0 + bh0 * 0.5
    ox = int(round(center_x - target_w * 0.5))
    oy = int(round(center_y - target_h * 0.5))
    ox = max(ax, min(ax + max(0, aw - target_w), ox))
    oy = max(ay, min(ay + max(0, ah - target_h), oy))
    return ox, oy, target_w, target_h


def _fit_rect(img_w: float, img_h: float, bounds: QRectF) -> QRectF:
    if img_w <= 0 or img_h <= 0 or bounds.width() <= 0 or bounds.height() <= 0:
        return bounds
    scale = min(bounds.width() / img_w, bounds.height() / img_h)
    w = img_w * scale
    h = img_h * scale
    return QRectF(bounds.center().x() - w * 0.5, bounds.center().y() - h * 0.5, w, h)


def _fmt_ms(ms: int) -> str:
    sec = max(0, int(ms)) / 1000.0
    m = int(sec // 60)
    rem = sec - m * 60
    return f"{m:02d}:{rem:05.2f}"


@dataclass
class _SlotState:
    path: str = ""
    image: QImage | None = None
    nat_w: int = 0
    nat_h: int = 0
    is_video: bool = False
    duration_ms: int = 0
    fps: float = 30.0
    file_size: int = 0
    error: str = ""

    @property
    def aspect(self) -> float:
        if self.nat_w > 0 and self.nat_h > 0:
            return _clamp_aspect(self.nat_w / float(self.nat_h))
        return 4.0 / 3.0

    def meta_text(self) -> str:
        parts: list[str] = []
        if self.nat_w > 0 and self.nat_h > 0:
            parts.append(f"{self.nat_w}×{self.nat_h}")
        if self.is_video and self.duration_ms > 0:
            parts.append(_fmt_ms(self.duration_ms))
        elif self.file_size > 0:
            if self.file_size >= 1024 * 1024:
                parts.append(f"{self.file_size / (1024 * 1024):.1f} MB")
            else:
                parts.append(f"{max(1, self.file_size // 1024)} KB")
        return " · ".join(parts)


class CompareCanvas(QWidget):
    """Dual-mode GPU/QPainter canvas supporting side-by-side and overlay curtain slider."""

    zoom_changed = Signal(float)

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setMouseTracking(True)
        self.mode = "side_by_side"  # "side_by_side" | "overlay_slider"
        self.sync_zoom_pan = True
        self.split_ratio = 0.5
        self.zoom_a = 1.0
        self.zoom_b = 1.0
        self.pan_a = QPointF(0.0, 0.0)
        self.pan_b = QPointF(0.0, 0.0)
        self.slot_a = _SlotState()
        self.slot_b = _SlotState()

        self._hover_div = False
        self._drag_div = False
        self._pan_slot: str | None = None
        self._last_pos = QPointF()

    def reset_view(self) -> None:
        self.zoom_a = 1.0
        self.zoom_b = 1.0
        self.pan_a = QPointF(0.0, 0.0)
        self.pan_b = QPointF(0.0, 0.0)
        self.zoom_changed.emit(1.0)
        self.update()

    def set_zoom_both(self, value: float) -> None:
        z = min(12.0, max(0.5, float(value)))
        self.zoom_a = z
        self.zoom_b = z
        self.zoom_changed.emit(z)
        self.update()

    def _scaled_rect(self, base: QRectF, container: QRectF, zoom: float, pan: QPointF) -> QRectF:
        w = base.width() * zoom
        h = base.height() * zoom
        cx = container.center().x() + pan.x() * container.width()
        cy = container.center().y() + pan.y() * container.height()
        return QRectF(cx - w * 0.5, cy - h * 0.5, w, h)

    def _is_over_divider(self, pos: QPointF) -> bool:
        if self.mode != "overlay_slider":
            return False
        sx = self.width() * min(0.98, max(0.02, self.split_ratio))
        return abs(pos.x() - sx) <= 14.0

    def _draw_slot_image(self, p: QPainter, state: _SlotState, target: QRectF) -> None:
        if state.image is not None and not state.image.isNull():
            p.drawImage(target, state.image)
        elif state.error:
            p.setPen(QColor("#F87171"))
            p.drawText(target, Qt.AlignmentFlag.AlignCenter, state.error)

    def _draw_badge(self, p: QPainter, label: str, state: _SlotState, rect: QRectF) -> None:
        name = os.path.basename(state.path) if state.path else "未选择"
        meta = state.meta_text()
        title = f"{label}  {name}" + (f"  ·  {meta}" if meta else "")
        fm = p.fontMetrics()
        tw = min(int(self.width() * 0.44), fm.horizontalAdvance(title) + 20)
        br = QRectF(rect.left(), rect.top(), max(80.0, float(tw)), 26.0)
        p.setPen(QPen(QColor(255, 255, 255, 36), 1.0))
        p.setBrush(QColor(12, 13, 18, 198))
        p.drawRoundedRect(br, 10.0, 10.0)
        p.setPen(QColor("#F1F5F9"))
        elided = fm.elidedText(title, Qt.TextElideMode.ElideMiddle, int(br.width() - 16))
        p.drawText(br.adjusted(10, 0, -6, 0), Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft, elided)

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        w, h = float(self.width()), float(self.height())
        p.fillRect(self.rect(), QColor(10, 11, 14))
        if w <= 4 or h <= 4:
            return

        if self.mode == "side_by_side":
            mid = round(w * 0.5)
            left_pane = QRectF(0.0, 0.0, max(1.0, mid - 0.5), h)
            right_pane = QRectF(mid + 0.5, 0.0, max(1.0, w - mid - 0.5), h)

            p.save()
            p.setClipRect(left_pane)
            base_a = _fit_rect(self.slot_a.nat_w, self.slot_a.nat_h, left_pane.adjusted(10, 10, -10, -10))
            self._draw_slot_image(p, self.slot_a, self._scaled_rect(base_a, left_pane, self.zoom_a, self.pan_a))
            p.restore()

            p.save()
            p.setClipRect(right_pane)
            base_b = _fit_rect(self.slot_b.nat_w, self.slot_b.nat_h, right_pane.adjusted(10, 10, -10, -10))
            self._draw_slot_image(p, self.slot_b, self._scaled_rect(base_b, right_pane, self.zoom_b, self.pan_b))
            p.restore()

            p.setPen(QPen(QColor(255, 255, 255, 42), 1.0))
            p.drawLine(QPointF(mid, 0.0), QPointF(mid, h))
        else:
            full = QRectF(0.0, 0.0, w, h)
            sx = round(w * min(0.98, max(0.02, self.split_ratio)))
            base_a = _fit_rect(self.slot_a.nat_w, self.slot_a.nat_h, full)
            base_b = _fit_rect(self.slot_b.nat_w, self.slot_b.nat_h, full)
            stage = base_a.united(base_b)
            t_a = self._scaled_rect(_fit_rect(self.slot_a.nat_w, self.slot_a.nat_h, stage), full, self.zoom_a, self.pan_a)
            t_b = self._scaled_rect(_fit_rect(self.slot_b.nat_w, self.slot_b.nat_h, stage), full, self.zoom_b, self.pan_b)

            p.save()
            p.setClipRect(QRectF(0.0, 0.0, sx, h))
            self._draw_slot_image(p, self.slot_a, t_a)
            p.restore()

            p.save()
            p.setClipRect(QRectF(sx, 0.0, max(0.0, w - sx), h))
            self._draw_slot_image(p, self.slot_b, t_b)
            p.restore()

            active = self._drag_div or self._hover_div
            p.setPen(QPen(QColor(255, 255, 255, 248 if active else 218), 2.5 if active else 1.75))
            p.drawLine(QPointF(sx, 0.0), QPointF(sx, h))

            r = 20.0 if self._drag_div else (18.5 if self._hover_div else 17.0)
            cy = h * 0.5
            p.setPen(QPen(QColor("#0A84FF") if self._drag_div else QColor(255, 255, 255, 228), 1.6))
            p.setBrush(QColor(22, 24, 32, 228))
            p.drawEllipse(QPointF(sx, cy), r, r)
            f = QFont(self.font())
            f.setPixelSize(11)
            f.setBold(True)
            p.setFont(f)
            p.setPen(QColor("#FFFFFF"))
            p.drawText(QRectF(sx - r, cy - r, r * 2.0, r * 2.0), Qt.AlignmentFlag.AlignCenter, "◂ ▸")

        f_badge = QFont(self.font())
        f_badge.setPixelSize(11)
        p.setFont(f_badge)
        self._draw_badge(p, "A", self.slot_a, QRectF(12, 10, w * 0.44, 26))
        self._draw_badge(p, "B", self.slot_b, QRectF(w * 0.54, 10, w * 0.44, 26))

    def mousePressEvent(self, event: QMouseEvent) -> None:
        pos = event.position()
        if event.button() == Qt.MouseButton.LeftButton and self._is_over_divider(pos):
            self._drag_div = True
            self.setCursor(Qt.CursorShape.SizeHorCursor)
            self.update()
            event.accept()
            return
        if event.button() in (Qt.MouseButton.LeftButton, Qt.MouseButton.MiddleButton):
            self._pan_slot = "a" if pos.x() < self.width() * 0.5 else "b"
            self._last_pos = pos
            self.setCursor(Qt.CursorShape.ClosedHandCursor)
            event.accept()

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        pos = event.position()
        if self._drag_div:
            self.split_ratio = min(0.98, max(0.02, pos.x() / max(1.0, float(self.width()))))
            self.update()
            event.accept()
            return
        if self._pan_slot is not None:
            pw = max(1.0, self.width() * (0.5 if self.mode == "side_by_side" else 1.0))
            ph = max(1.0, float(self.height()))
            dx = (pos.x() - self._last_pos.x()) / pw
            dy = (pos.y() - self._last_pos.y()) / ph
            self._last_pos = pos
            self._apply_pan(dx, dy, self._pan_slot)
            event.accept()
            return
        over = self._is_over_divider(pos)
        if over != self._hover_div:
            self._hover_div = over
            self.setCursor(Qt.CursorShape.SizeHorCursor if over else Qt.CursorShape.ArrowCursor)
            self.update()

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        self._drag_div = False
        self._pan_slot = None
        self.setCursor(Qt.CursorShape.SizeHorCursor if self._hover_div else Qt.CursorShape.ArrowCursor)
        self.update()

    def mouseDoubleClickEvent(self, event: QMouseEvent) -> None:
        if self.zoom_a > 1.05 or self.zoom_b > 1.05:
            self.reset_view()
        else:
            self.set_zoom_both(1.5)

    def wheelEvent(self, event: QWheelEvent) -> None:
        delta = event.angleDelta().y()
        if delta == 0:
            return
        factor = math.exp(max(-4.0, min(4.0, delta * 0.0018)))
        slot = "a" if event.position().x() < self.width() * 0.5 else "b"
        if self.sync_zoom_pan or self.mode == "overlay_slider":
            nxt = min(12.0, max(0.5, self.zoom_a * factor))
            self.zoom_a = nxt
            self.zoom_b = nxt
            self.zoom_changed.emit(nxt)
        elif slot == "a":
            self.zoom_a = min(12.0, max(0.5, self.zoom_a * factor))
            self.zoom_changed.emit(self.zoom_a)
        else:
            self.zoom_b = min(12.0, max(0.5, self.zoom_b * factor))
            self.zoom_changed.emit(self.zoom_b)
        self.update()
        event.accept()

    def _apply_pan(self, dx: float, dy: float, slot: str) -> None:
        def _clamp(p: QPointF, z: float) -> QPointF:
            lim = max(0.0, (z - 1.0) * 0.65)
            return QPointF(max(-lim, min(lim, p.x())), max(-lim, min(lim, p.y())))

        if self.sync_zoom_pan or self.mode == "overlay_slider":
            nxt = _clamp(QPointF(self.pan_a.x() + dx, self.pan_a.y() + dy), self.zoom_a)
            self.pan_a = nxt
            self.pan_b = QPointF(nxt)
        elif slot == "a":
            self.pan_a = _clamp(QPointF(self.pan_a.x() + dx, self.pan_a.y() + dy), self.zoom_a)
        else:
            self.pan_b = _clamp(QPointF(self.pan_b.x() + dx, self.pan_b.y() + dy), self.zoom_b)
        self.update()


class CompareWorkspace(QWidget):
    """Full A/B comparison workspace with synchronized dual video playback and adaptive sizing."""

    exit_requested = Signal()
    adapt_requested = Signal(str, float, float, int)  # mode, aspect_a, aspect_b, chrome_h

    def __init__(
        self,
        cache: ImageCacheManager,
        wheel_scroll_enabled: bool = True,
        frame_converter=None,
        parent: QWidget | None = None,
    ) -> None:
        super().__init__(parent)
        self._cache = cache
        self._frame_converter = frame_converter
        self._items: list[str] = []
        self._target_slot = "b"
        self._is_playing = False
        self._scrubbing = False
        self._was_playing_scrub = False
        self._duration_ms = 0
        self._audio_mode = "a"  # "a" | "b" | "mute"
        self._players_ready = False
        self._player_a = None
        self._player_b = None
        self._audio_a = None
        self._audio_b = None
        self._sink_a = None
        self._sink_b = None

        root = QVBoxLayout(self)
        root.setContentsMargins(0, 0, 0, 0)
        root.setSpacing(0)

        # Top control bar
        self.top_bar = QWidget(self)
        self.top_bar.setFixedHeight(48)
        tb = QHBoxLayout(self.top_bar)
        tb.setContentsMargins(12, 6, 12, 6)
        tb.setSpacing(6)

        self.btn_side = SmoothButton("左右平铺", radius=7.0, pad_x=10, pad_y=4)
        self.btn_overlay = SmoothButton("叠放滑块", radius=7.0, pad_x=10, pad_y=4)
        self.btn_side.clicked.connect(lambda: self.set_mode("side_by_side"))
        self.btn_overlay.clicked.connect(lambda: self.set_mode("overlay_slider"))
        tb.addWidget(self.btn_side)
        tb.addWidget(self.btn_overlay)

        self.btn_sync = SmoothButton("同步缩放", radius=7.0, pad_x=10, pad_y=4)
        self.btn_sync.clicked.connect(self._toggle_sync)
        tb.addWidget(self.btn_sync)

        btn_swap = SmoothButton("A↔B", radius=7.0, pad_x=10, pad_y=4)
        btn_swap.clicked.connect(self.swap_slots)
        tb.addWidget(btn_swap)

        btn_adapt = SmoothButton("自适应窗口", radius=7.0, pad_x=10, pad_y=4)
        btn_adapt.clicked.connect(self._emit_adapt)
        tb.addWidget(btn_adapt)

        btn_open_a = SmoothButton("选A…", radius=7.0, pad_x=8, pad_y=4)
        btn_open_b = SmoothButton("选B…", radius=7.0, pad_x=8, pad_y=4)
        btn_open_a.clicked.connect(lambda: self._pick_external("a"))
        btn_open_b.clicked.connect(lambda: self._pick_external("b"))
        tb.addWidget(btn_open_a)
        tb.addWidget(btn_open_b)

        tb.addStretch(1)

        self.btn_target_a = SmoothButton("底栏→A", radius=7.0, pad_x=8, pad_y=4)
        self.btn_target_b = SmoothButton("底栏→B", radius=7.0, pad_x=8, pad_y=4)
        self.btn_target_a.clicked.connect(lambda: self._set_target_slot("a"))
        self.btn_target_b.clicked.connect(lambda: self._set_target_slot("b"))
        tb.addWidget(self.btn_target_a)
        tb.addWidget(self.btn_target_b)

        self.lbl_zoom = QLabel("100%")
        self.lbl_zoom.setStyleSheet("font-size: 11px; color: #CBD5E1; min-width: 42px;")
        self.lbl_zoom.setAlignment(Qt.AlignmentFlag.AlignCenter)
        tb.addWidget(self.lbl_zoom)

        btn_exit = SmoothButton(
            "退出对比",
            radius=7.0,
            bg=QColor("#0A84FF"),
            hover_bg=QColor("#1E90FF"),
            pressed_bg=QColor("#0070E0"),
            text_color=QColor("#FFFFFF"),
            pad_x=12,
            pad_y=4,
        )
        btn_exit.clicked.connect(self.exit_requested.emit)
        tb.addWidget(btn_exit)
        root.addWidget(self.top_bar)

        # Canvas
        self.canvas = CompareCanvas(self)
        self.canvas.zoom_changed.connect(lambda z: self.lbl_zoom.setText(f"{round(z * 100)}%"))
        root.addWidget(self.canvas, 1)

        # Unified video sync bar
        self.video_bar = QWidget(self)
        self.video_bar.setFixedHeight(48)
        vb = QHBoxLayout(self.video_bar)
        vb.setContentsMargins(12, 6, 12, 6)
        vb.setSpacing(6)

        btn_m1s = SmoothButton("-1s", radius=6.0, pad_x=8, pad_y=3)
        btn_m1f = SmoothButton("-1帧", radius=6.0, pad_x=8, pad_y=3)
        self.btn_play = SmoothButton("播放", radius=6.0, bg=QColor("#0A84FF"), hover_bg=QColor("#1E90FF"), text_color=QColor("#FFFFFF"), pad_x=12, pad_y=3)
        btn_p1f = SmoothButton("+1帧", radius=6.0, pad_x=8, pad_y=3)
        btn_p1s = SmoothButton("+1s", radius=6.0, pad_x=8, pad_y=3)
        btn_m1s.clicked.connect(lambda: self.step_seconds(-1.0))
        btn_m1f.clicked.connect(lambda: self.step_frames(-1))
        self.btn_play.clicked.connect(self.toggle_play)
        btn_p1f.clicked.connect(lambda: self.step_frames(1))
        btn_p1s.clicked.connect(lambda: self.step_seconds(1.0))
        for b in (btn_m1s, btn_m1f, self.btn_play, btn_p1f, btn_p1s):
            vb.addWidget(b)

        self.slider_pos = QSlider(Qt.Orientation.Horizontal)
        self.slider_pos.setRange(0, 1000)
        self.slider_pos.sliderPressed.connect(self._on_scrub_start)
        self.slider_pos.sliderMoved.connect(self._on_scrub_move)
        self.slider_pos.sliderReleased.connect(self._on_scrub_end)
        vb.addWidget(self.slider_pos, 1)

        self.lbl_time = QLabel("00:00.00 / 00:00.00")
        self.lbl_time.setStyleSheet("font-size: 11px; color: #CBD5E1; font-family: Consolas, monospace;")
        vb.addWidget(self.lbl_time)

        self.cmb_rate = QComboBox()
        for lbl, r in (("0.5x", 0.5), ("1x", 1.0), ("1.5x", 1.5), ("2x", 2.0)):
            self.cmb_rate.addItem(lbl, r)
        self.cmb_rate.setCurrentIndex(1)
        self.cmb_rate.currentIndexChanged.connect(self._on_rate_changed)
        vb.addWidget(self.cmb_rate)

        self.cmb_audio = QComboBox()
        self.cmb_audio.addItem("仅 A 音轨", "a")
        self.cmb_audio.addItem("仅 B 音轨", "b")
        self.cmb_audio.addItem("静音", "mute")
        self.cmb_audio.currentIndexChanged.connect(self._on_audio_changed)
        vb.addWidget(self.cmb_audio)
        self.video_bar.hide()
        root.addWidget(self.video_bar)

        # Bottom thumbnail picker reusing FilmstripBar
        self.filmstrip = FilmstripBar(cache, thumb_size=60, parent=self)
        self.filmstrip.set_wheel_scroll_enabled(wheel_scroll_enabled)
        self.filmstrip.index_selected.connect(self._on_strip_selected)
        root.addWidget(self.filmstrip)

        self._sync_timer = QTimer(self)
        self._sync_timer.setInterval(250)
        self._sync_timer.timeout.connect(self._sync_video_drift)

        self._refresh_toggle_styles()

    def set_wheel_scroll_enabled(self, enabled: bool) -> None:
        self.filmstrip.set_wheel_scroll_enabled(enabled)

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        paint_frosted_panel(self, p, radius=0.0, tint=QColor(11, 12, 16, 248), border_alpha=0)

    def _ensure_players(self) -> None:
        if self._players_ready:
            return
        from PySide6.QtMultimedia import QAudioOutput, QMediaPlayer, QVideoSink

        self._player_a = QMediaPlayer(self)
        self._player_b = QMediaPlayer(self)
        self._audio_a = QAudioOutput(self)
        self._audio_b = QAudioOutput(self)
        self._sink_a = QVideoSink(self)
        self._sink_b = QVideoSink(self)
        self._player_a.setAudioOutput(self._audio_a)
        self._player_b.setAudioOutput(self._audio_b)
        self._player_a.setVideoSink(self._sink_a)
        self._player_b.setVideoSink(self._sink_b)
        self._player_a.setLoops(QMediaPlayer.Loops.Infinite)
        self._player_b.setLoops(QMediaPlayer.Loops.Infinite)
        self._sink_a.videoFrameChanged.connect(lambda frame: self._on_video_frame("a", frame))
        self._sink_b.videoFrameChanged.connect(lambda frame: self._on_video_frame("b", frame))
        self._player_a.positionChanged.connect(lambda pos: self._on_pos_changed("a", pos))
        self._player_b.positionChanged.connect(lambda pos: self._on_pos_changed("b", pos))
        self._player_a.durationChanged.connect(lambda d: self._on_dur_changed("a", d))
        self._player_b.durationChanged.connect(lambda d: self._on_dur_changed("b", d))
        self._apply_audio_mode()
        self._players_ready = True

    def open_compare(self, items: list[str], path_a: str, path_b: str) -> None:
        self._items = list(items)
        self._target_slot = "b"
        self.canvas.mode = "side_by_side"
        self.canvas.reset_view()
        if self._items:
            self.filmstrip.show()
            idx = self._items.index(path_b) if path_b in self._items else 0
            self.filmstrip.set_images(self._items, idx)
        else:
            self.filmstrip.hide()
        self.load_slot("a", path_a, adapt=False)
        self.load_slot("b", path_b, adapt=False)
        self._refresh_toggle_styles()
        self._emit_adapt()

    def load_slot(self, slot: str, path: str, adapt: bool = True) -> None:
        if not path:
            return
        norm = os.path.normpath(path)
        is_vid = is_video_file(norm)
        fsize = 0
        try:
            fsize = os.path.getsize(norm)
        except OSError:
            pass
        state = _SlotState(path=norm, is_video=is_vid, file_size=fsize)

        if is_vid:
            meta = probe_video(norm)
            state.duration_ms = max(0, int(meta.duration_ms))
            state.fps = meta.fps if meta.fps > 0 else 30.0
            state.nat_w = max(0, int(meta.width))
            state.nat_h = max(0, int(meta.height))
            loaded = load_image_sync(norm)
            if not loaded.qimage.isNull():
                state.image = loaded.qimage
                if state.nat_w <= 0:
                    state.nat_w = loaded.qimage.width()
                    state.nat_h = loaded.qimage.height()
            self._ensure_players()
            player = self._player_a if slot == "a" else self._player_b
            player.setSource(QUrl.fromLocalFile(norm))
            if self._is_playing:
                player.play()
        else:
            if self._players_ready:
                player = self._player_a if slot == "a" else self._player_b
                player.stop()
                player.setSource(QUrl())
            loaded = load_image_sync(norm)
            if loaded.error:
                state.error = loaded.error
            else:
                state.image = loaded.qimage
                state.nat_w = loaded.qimage.width()
                state.nat_h = loaded.qimage.height()

        if slot == "a":
            self.canvas.slot_a = state
        else:
            self.canvas.slot_b = state

        self._update_badges()
        self._update_video_bar_visibility()
        self.canvas.update()
        if adapt:
            self._emit_adapt()

    def _update_badges(self) -> None:
        badges: dict[str, str] = {}
        pa = self.canvas.slot_a.path
        pb = self.canvas.slot_b.path
        if pa and pb and os.path.normcase(pa) == os.path.normcase(pb):
            badges[pa] = "A/B"
        else:
            if pa:
                badges[pa] = "A"
            if pb:
                badges[pb] = "B"
        self.filmstrip.set_badges(badges)

    def _update_video_bar_visibility(self) -> None:
        has_vid = self.canvas.slot_a.is_video or self.canvas.slot_b.is_video
        self.video_bar.setVisible(has_vid)
        self._duration_ms = max(
            self.canvas.slot_a.duration_ms if self.canvas.slot_a.is_video else 0,
            self.canvas.slot_b.duration_ms if self.canvas.slot_b.is_video else 0,
        )
        self.slider_pos.setRange(0, max(1, self._duration_ms))
        if has_vid:
            self._sync_timer.start()
        else:
            self._sync_timer.stop()
            self._is_playing = False
            self.btn_play.setText("播放")

    def _emit_adapt(self) -> None:
        chrome = self.top_bar.height() + (self.video_bar.height() if self.video_bar.isVisible() else 0) + (
            self.filmstrip.height() if self.filmstrip.isVisible() else 0
        )
        self.adapt_requested.emit(self.canvas.mode, self.canvas.slot_a.aspect, self.canvas.slot_b.aspect, chrome)

    def set_mode(self, mode: str) -> None:
        if mode not in ("side_by_side", "overlay_slider"):
            return
        self.canvas.mode = mode
        self.canvas.reset_view()
        self._refresh_toggle_styles()
        self._emit_adapt()

    def _toggle_sync(self) -> None:
        self.canvas.sync_zoom_pan = not self.canvas.sync_zoom_pan
        self._refresh_toggle_styles()

    def _set_target_slot(self, slot: str) -> None:
        self._target_slot = slot
        self._refresh_toggle_styles()

    def swap_slots(self) -> None:
        self.canvas.slot_a, self.canvas.slot_b = self.canvas.slot_b, self.canvas.slot_a
        self.canvas.zoom_a, self.canvas.zoom_b = self.canvas.zoom_b, self.canvas.zoom_a
        self.canvas.pan_a, self.canvas.pan_b = self.canvas.pan_b, self.canvas.pan_a
        if self._players_ready:
            sa = self._player_a.source()
            sb = self._player_b.source()
            pos = self.slider_pos.value()
            self._player_a.stop()
            self._player_b.stop()
            self._player_a.setSource(sb)
            self._player_b.setSource(sa)
            self._player_a.setPosition(pos)
            self._player_b.setPosition(pos)
            if self._is_playing:
                if self.canvas.slot_a.is_video:
                    self._player_a.play()
                if self.canvas.slot_b.is_video:
                    self._player_b.play()
        self._update_badges()
        self.canvas.update()

    def _refresh_toggle_styles(self) -> None:
        def _style(btn: SmoothButton, active: bool) -> None:
            btn.set_palette(
                bg=QColor("#0A84FF") if active else QColor(255, 255, 255, 16),
                hover_bg=QColor("#1E90FF") if active else QColor(255, 255, 255, 28),
                text_color=QColor("#FFFFFF") if active else QColor("#E2E8F0"),
            )

        _style(self.btn_side, self.canvas.mode == "side_by_side")
        _style(self.btn_overlay, self.canvas.mode == "overlay_slider")
        _style(self.btn_sync, self.canvas.sync_zoom_pan)
        _style(self.btn_target_a, self._target_slot == "a")
        _style(self.btn_target_b, self._target_slot == "b")

    def _pick_external(self, slot: str) -> None:
        path, _ = QFileDialog.getOpenFileName(self, f"选择对比对象 {slot.upper()}", "", "所有支持媒体 (*.*)")
        if path:
            self.load_slot(slot, path, adapt=True)

    def _on_strip_selected(self, idx: int) -> None:
        if 0 <= idx < len(self._items):
            self.load_slot(self._target_slot, self._items[idx], adapt=True)

    def _on_video_frame(self, slot: str, frame) -> None:
        if self._frame_converter is None:
            return
        qimg = self._frame_converter(frame)
        if qimg is None or qimg.isNull():
            return
        st = self.canvas.slot_a if slot == "a" else self.canvas.slot_b
        st.image = qimg
        if st.nat_w <= 0:
            st.nat_w = qimg.width()
            st.nat_h = qimg.height()
        self.canvas.update()

    def _on_pos_changed(self, slot: str, pos: int) -> None:
        if self._scrubbing:
            return
        primary = "a" if self.canvas.slot_a.is_video else "b"
        if slot == primary:
            self.slider_pos.setValue(max(0, min(self.slider_pos.maximum(), int(pos))))
            self.lbl_time.setText(f"{_fmt_ms(pos)} / {_fmt_ms(self._duration_ms)}")

    def _on_dur_changed(self, slot: str, dur: int) -> None:
        st = self.canvas.slot_a if slot == "a" else self.canvas.slot_b
        if dur > 0:
            st.duration_ms = int(dur)
            self._update_video_bar_visibility()

    def _sync_video_drift(self) -> None:
        if not self._is_playing or not self._players_ready or self._scrubbing:
            return
        if not (self.canvas.slot_a.is_video and self.canvas.slot_b.is_video):
            return
        ta = self._player_a.position()
        tb = self._player_b.position()
        if abs(ta - tb) > 80 and self.canvas.slot_b.duration_ms > 0:
            self._player_b.setPosition(min(ta, max(0, self.canvas.slot_b.duration_ms - 40)))

    def toggle_play(self) -> None:
        if not self._players_ready:
            return
        self._is_playing = not self._is_playing
        self.btn_play.setText("暂停" if self._is_playing else "播放")
        if self._is_playing:
            if self.canvas.slot_a.is_video:
                self._player_a.play()
            if self.canvas.slot_b.is_video:
                self._player_b.play()
        else:
            self._player_a.pause()
            self._player_b.pause()

    def step_seconds(self, delta_sec: float) -> None:
        self._seek_all(self.slider_pos.value() + int(round(delta_sec * 1000.0)))

    def step_frames(self, delta: int) -> None:
        fps = max(1.0, self.canvas.slot_a.fps if self.canvas.slot_a.is_video else self.canvas.slot_b.fps)
        step_ms = max(1, int(round(1000.0 / fps)))
        if self._is_playing:
            self.toggle_play()
        self._seek_all(self.slider_pos.value() + delta * step_ms)

    def _seek_all(self, target_ms: int) -> None:
        t = max(0, min(max(1, self._duration_ms), int(target_ms)))
        self.slider_pos.setValue(t)
        self.lbl_time.setText(f"{_fmt_ms(t)} / {_fmt_ms(self._duration_ms)}")
        if self._players_ready:
            if self.canvas.slot_a.is_video:
                self._player_a.setPosition(min(t, max(0, self.canvas.slot_a.duration_ms or t)))
            if self.canvas.slot_b.is_video:
                self._player_b.setPosition(min(t, max(0, self.canvas.slot_b.duration_ms or t)))

    def _on_scrub_start(self) -> None:
        self._scrubbing = True
        self._was_playing_scrub = self._is_playing
        if self._players_ready:
            self._player_a.pause()
            self._player_b.pause()

    def _on_scrub_move(self, val: int) -> None:
        self.lbl_time.setText(f"{_fmt_ms(val)} / {_fmt_ms(self._duration_ms)}")
        self._seek_all(val)

    def _on_scrub_end(self) -> None:
        self._scrubbing = False
        if self._was_playing_scrub and self._players_ready:
            if self.canvas.slot_a.is_video:
                self._player_a.play()
            if self.canvas.slot_b.is_video:
                self._player_b.play()

    def _on_rate_changed(self) -> None:
        if not self._players_ready:
            return
        r = float(self.cmb_rate.currentData() or 1.0)
        self._player_a.setPlaybackRate(r)
        self._player_b.setPlaybackRate(r)

    def _apply_audio_mode(self) -> None:
        if not self._audio_a or not self._audio_b:
            return
        self._audio_a.setMuted(self._audio_mode != "a")
        self._audio_b.setMuted(self._audio_mode != "b")

    def _on_audio_changed(self) -> None:
        self._audio_mode = str(self.cmb_audio.currentData() or "a")
        self._apply_audio_mode()

    def teardown(self) -> None:
        self._sync_timer.stop()
        self._is_playing = False
        if self._players_ready:
            for p in (self._player_a, self._player_b):
                if p is not None:
                    try:
                        p.stop()
                        p.setSource(QUrl())
                    except Exception:
                        pass
