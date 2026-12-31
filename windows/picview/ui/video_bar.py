"""Apple Photos-style expandable frosted playback scrubber, floating frame preview, and control bar."""

from __future__ import annotations

from PySide6.QtCore import (
    QEasingCurve,
    QPoint,
    QPointF,
    QRectF,
    QSize,
    Qt,
    QVariantAnimation,
    Signal,
)
from PySide6.QtGui import QColor, QFont, QImage, QMouseEvent, QPainter, QPainterPath, QPen, QPixmap
from PySide6.QtWidgets import (
    QHBoxLayout,
    QLabel,
    QMenu,
    QPushButton,
    QWidget,
)

from .overlays import IconButton
from .theme import SmoothButton, get_icon, paint_frosted_panel


def _fmt_ms(ms: int) -> str:
    sec = max(0.0, ms / 1000.0)
    m = int(sec // 60)
    s = sec % 60.0
    return f"{m:02d}:{s:05.2f}"


def _fmt_ms_short(ms: int) -> str:
    total = int(max(0.0, ms / 1000.0))
    return f"{total // 60:02d}:{total % 60:02d}"


class VideoPreviewPopup(QWidget):
    """Floating anti-aliased frame preview card displayed above the video scrubber playhead."""

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent, Qt.WindowType.ToolTip | Qt.WindowType.FramelessWindowHint)
        self.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, True)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self._qimg: QImage | None = None
        self._time_ms: int = 0
        self._frame_no: int = 1
        self._scrubbing: bool = False
        self.resize(172, 104)
        self.hide()

    def show_preview(
        self,
        qimg: QImage | None,
        time_ms: int,
        frame_no: int,
        anchor_x_in_parent: int,
        bar_top_y_in_parent: int,
        parent_canvas_w: int,
        scrubbing: bool,
    ) -> None:
        w, h = (224, 136) if scrubbing else (184, 110)
        if self.width() != w or self.height() != h:
            self.resize(w, h)
        if qimg is not None and not qimg.isNull():
            self._qimg = qimg
        elif self._qimg is None:
            self._qimg = None
        self._time_ms = max(0, int(time_ms))
        self._frame_no = max(1, int(frame_no))
        self._scrubbing = bool(scrubbing)

        x = max(12, min(max(12, parent_canvas_w - w - 12), anchor_x_in_parent - w // 2))
        y = max(52, bar_top_y_in_parent - h - 10)
        if self.parentWidget():
            self.move(self.parentWidget().mapToGlobal(QPoint(x, y)))
        else:
            self.move(x, y)
        self.show()
        self.raise_()
        self.update()

    def update_frame(self, qimg: QImage) -> None:
        if qimg is not None and not qimg.isNull():
            self._qimg = qimg
            if self.isVisible():
                self.update()

    def clear_image(self) -> None:
        self._qimg = None

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        p.setRenderHint(QPainter.RenderHint.TextAntialiasing, True)

        rect = QRectF(self.rect()).adjusted(0.5, 0.5, -0.5, -0.5)
        clip = QPainterPath()
        clip.addRoundedRect(rect, 10.0, 10.0)
        p.fillPath(clip, QColor(11, 12, 16, 242))

        p.save()
        p.setClipPath(clip)
        if self._qimg is not None and not self._qimg.isNull():
            iw = max(1, self._qimg.width())
            ih = max(1, self._qimg.height())
            scale = min(rect.width() / iw, rect.height() / ih)
            dw = iw * scale
            dh = ih * scale
            dst = QRectF(
                rect.left() + (rect.width() - dw) * 0.5,
                rect.top() + (rect.height() - dh) * 0.5,
                dw,
                dh,
            )
            p.drawImage(dst, self._qimg, QRectF(self._qimg.rect()))
        else:
            ico = get_icon("film", "#94A3B8", 28)
            cx = int(rect.center().x()) - 14
            cy = int(rect.center().y()) - 18
            ico.paint(p, cx, cy, 28, 28)

        label_text = f"{_fmt_ms(self._time_ms)} · 帧 {self._frame_no}"
        font = QFont("Consolas", 9)
        font.setBold(True)
        p.setFont(font)
        fm = p.fontMetrics()
        pill_w = min(rect.width() - 14.0, float(fm.horizontalAdvance(label_text) + 16))
        pill_h = float(fm.height() + 6)
        pill_rect = QRectF(
            rect.center().x() - pill_w * 0.5,
            rect.bottom() - pill_h - 6.0,
            pill_w,
            pill_h,
        )
        p.setPen(QPen(QColor(255, 255, 255, 42), 1.0))
        p.setBrush(QColor(8, 9, 12, 204))
        p.drawRoundedRect(pill_rect, pill_h * 0.5, pill_h * 0.5)
        p.setPen(QColor(248, 250, 252))
        p.drawText(pill_rect, Qt.AlignmentFlag.AlignCenter, label_text)
        p.restore()

        p.setPen(QPen(QColor(255, 255, 255, 110 if self._scrubbing else 62), 1.0))
        p.setBrush(Qt.BrushStyle.NoBrush)
        p.drawPath(clip)


class VideoScrubberWidget(QWidget):
    """Apple Photos-style progressive 16-tile filmstrip scrubber that stretches while dragging."""

    FILMSTRIP_SLOTS = 16

    scrub_pressed = Signal(int)
    scrub_moved = Signal(int, int)
    scrub_finished = Signal(int)
    scrubbing_changed = Signal(bool)
    hover_preview_requested = Signal(int, int)
    hover_preview_cleared = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setMouseTracking(True)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setMinimumWidth(145)
        self.setFixedHeight(28)

        self._duration_ms: int = 0
        self._pos_ms: int = 0
        self._slim: bool = False
        self._track_h: float = 26.0
        self._slots: list[QImage | None] = [None] * self.FILMSTRIP_SLOTS
        self._strip_rev: int = 0
        self._strip_cache_key: tuple[int, int, int, int, int] | None = None
        self._strip_cache_pm: QPixmap | None = None

        self._is_pressing: bool = False
        self._scrubbing: bool = False
        self._press_start_x: float = 0.0
        self._press_start_frac: float = 0.0
        self._scrub_frac: float = 0.0
        self._hover_frac: float | None = None

    def set_slim_mode(self, slim: bool) -> None:
        self._slim = bool(slim)
        self.setMinimumWidth(84 if self._slim else 145)
        if not self._scrubbing:
            self._track_h = 20.0 if self._slim else 26.0
            self.setFixedHeight(max(24, int(round(self._track_h + 4.0))))
        self.update()

    def set_track_height(self, height: float) -> None:
        self._track_h = max(20.0, float(height))
        self.setFixedHeight(max(24, int(round(self._track_h + 4.0))))
        self.update()

    def set_duration_ms(self, dur_ms: int) -> None:
        self._duration_ms = max(0, int(dur_ms))
        self.update()

    def set_position_ms(self, pos_ms: int) -> None:
        self._pos_ms = max(0, int(pos_ms))
        if not self._is_pressing and not self._scrubbing:
            self.update()

    def clear_filmstrip(self) -> None:
        self._slots = [None] * self.FILMSTRIP_SLOTS
        self._strip_rev += 1
        self._strip_cache_pm = None
        self.update()

    def set_filmstrip_slot(self, slot_idx: int, qimg: QImage) -> None:
        if 0 <= slot_idx < self.FILMSTRIP_SLOTS and not qimg.isNull():
            self._slots[slot_idx] = qimg
            self._strip_rev += 1
            self.update()

    def filmstrip_fallback(self, time_ms: int) -> QImage | None:
        dur = max(1, self._duration_ms)
        frac = min(1.0, max(0.0, time_ms / float(dur)))
        target = min(self.FILMSTRIP_SLOTS - 1, max(0, int(frac * self.FILMSTRIP_SLOTS)))
        if self._slots[target] is not None:
            return self._slots[target]
        best: QImage | None = None
        best_dist = 999
        for i, img in enumerate(self._slots):
            if img is not None and abs(i - target) < best_dist:
                best = img
                best_dist = abs(i - target)
        return best

    def _displayed_fraction(self) -> float:
        if self._is_pressing or self._scrubbing:
            return self._scrub_frac
        if self._duration_ms <= 0:
            return 0.0
        return min(1.0, max(0.0, self._pos_ms / float(self._duration_ms)))

    def playhead_x(self, time_ms: int | None = None) -> int:
        if time_ms is None:
            frac = self._displayed_fraction()
        else:
            frac = min(1.0, max(0.0, time_ms / float(max(1, self._duration_ms))))
        return int(round(frac * max(1, self.width())))

    def _x_to_frac(self, x: float) -> float:
        return min(1.0, max(0.0, x / max(1.0, float(self.width()))))

    def mousePressEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self._press_start_x = float(event.position().x())
            frac = self._x_to_frac(self._press_start_x)
            self._press_start_frac = frac
            self._scrub_frac = frac
            self._is_pressing = True
            self._hover_frac = frac
            t_ms = int(round(frac * max(0, self._duration_ms)))
            self.scrub_pressed.emit(t_ms)
            self.update()
            event.accept()
            return
        super().mousePressEvent(event)

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        pos_x = float(event.position().x())
        frac = self._x_to_frac(pos_x)
        if self._is_pressing and (event.buttons() & Qt.MouseButton.LeftButton):
            if not self._scrubbing and abs(pos_x - self._press_start_x) >= 4.0:
                self._scrubbing = True
                self.scrubbing_changed.emit(True)
            if self._scrubbing:
                self._scrub_frac = frac
                self._hover_frac = frac
                t_ms = int(round(frac * max(0, self._duration_ms)))
                anchor_x = int(round(frac * max(1, self.width())))
                self.scrub_moved.emit(t_ms, anchor_x)
                self.update()
            event.accept()
            return

        self._hover_frac = frac
        if not self._scrubbing and self._duration_ms > 0:
            t_ms = int(round(frac * max(0, self._duration_ms)))
            anchor_x = int(round(frac * max(1, self.width())))
            self.hover_preview_requested.emit(t_ms, anchor_x)
        self.update()
        super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton and self._is_pressing:
            final_frac = (
                self._x_to_frac(float(event.position().x()))
                if self._scrubbing
                else self._press_start_frac
            )
            final_ms = int(round(final_frac * max(0, self._duration_ms)))
            was_scrub = self._scrubbing
            self._is_pressing = False
            self._scrubbing = False
            self._scrub_frac = final_frac
            if was_scrub:
                self.scrubbing_changed.emit(False)
            self.scrub_finished.emit(final_ms)
            self.update()
            event.accept()
            return
        super().mouseReleaseEvent(event)

    def leaveEvent(self, event) -> None:
        self._hover_frac = None
        if not self._scrubbing:
            self.hover_preview_cleared.emit()
        self.update()
        super().leaveEvent(event)

    def _get_strip_pixmap(self, track_w: float, track_h: float, radius: float) -> QPixmap:
        dpr = max(1.0, float(self.devicePixelRatioF()))
        key = (
            max(1, int(round(track_w))),
            max(1, int(round(track_h))),
            int(round(dpr * 100)),
            int(round(radius * 10)),
            self._strip_rev,
        )
        if self._strip_cache_pm is not None and self._strip_cache_key == key:
            return self._strip_cache_pm

        pw = max(2, int(round(track_w * dpr)))
        ph = max(2, int(round(track_h * dpr)))
        pm = QPixmap(pw, ph)
        pm.fill(Qt.GlobalColor.transparent)
        sp = QPainter(pm)
        sp.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        sp.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)

        local_rect = QRectF(0.0, 0.0, float(pw), float(ph))
        clip = QPainterPath()
        clip.addRoundedRect(local_rect, radius * dpr, radius * dpr)
        sp.setClipPath(clip)
        sp.fillRect(local_rect, QColor(255, 255, 255, 22))

        tile_w = float(pw) / float(self.FILMSTRIP_SLOTS)
        for i in range(self.FILMSTRIP_SLOTS):
            tx = i * tile_w
            tile_rect = QRectF(tx, 0.0, tile_w + dpr, float(ph))
            img = self._slots[i]
            if img is not None and not img.isNull():
                iw = max(1.0, float(img.width()))
                ih = max(1.0, float(img.height()))
                tile_aspect = max(0.1, tile_rect.width() / max(1.0, tile_rect.height()))
                img_aspect = iw / ih
                if img_aspect > tile_aspect:
                    crop_w = ih * tile_aspect
                    src = QRectF((iw - crop_w) * 0.5, 0.0, crop_w, ih)
                else:
                    crop_h = iw / tile_aspect
                    src = QRectF(0.0, (ih - crop_h) * 0.5, iw, crop_h)
                sp.drawImage(tile_rect, img, src)
            else:
                sp.fillRect(tile_rect, QColor(255, 255, 255, 18 if i % 2 == 0 else 12))
            if i > 0:
                sp.fillRect(QRectF(tx - 0.5 * dpr, dpr, dpr, max(1.0, float(ph) - 2.0 * dpr)), QColor(0, 0, 0, 58))
        sp.end()
        pm.setDevicePixelRatio(dpr)
        self._strip_cache_key = key
        self._strip_cache_pm = pm
        return pm

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)

        w = float(self.width())
        h_total = float(self.height())
        frac = self._displayed_fraction()

        if self._slim and not self._scrubbing:
            bar_h = 6.0
            top_y = (h_total - bar_h) * 0.5
            track_rect = QRectF(4.0, top_y, max(6.0, w - 8.0), bar_h)
            play_x = track_rect.left() + frac * track_rect.width()
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(QColor(255, 255, 255, 52))
            p.drawRoundedRect(track_rect, bar_h * 0.5, bar_h * 0.5)
            played_w = max(0.0, play_x - track_rect.left())
            if played_w > 0.5:
                p.setBrush(QColor(255, 255, 255, 225))
                p.drawRoundedRect(QRectF(track_rect.left(), track_rect.top(), played_w, bar_h), bar_h * 0.5, bar_h * 0.5)
            if self._hover_frac is not None:
                hx = max(track_rect.left() + 1.0, min(track_rect.right() - 1.0, track_rect.left() + self._hover_frac * track_rect.width()))
                p.setBrush(QColor(255, 255, 255, 175))
                p.drawRoundedRect(QRectF(hx - 0.75, top_y - 2.0, 1.5, bar_h + 4.0), 0.75, 0.75)
            knob_r = 5.0
            kx = max(track_rect.left(), min(track_rect.right(), play_x))
            ky = h_total * 0.5
            p.setBrush(QColor(0, 0, 0, 130))
            p.drawEllipse(QPointF(kx, ky + 0.8), knob_r + 0.6, knob_r + 0.6)
            p.setBrush(QColor(255, 255, 255, 248))
            p.drawEllipse(QPointF(kx, ky), knob_r, knob_r)
            return

        th = min(h_total - 4.0, self._track_h)
        top_y = (h_total - th) * 0.5
        track_rect = QRectF(0.5, top_y, max(4.0, w - 1.0), th)
        radius = 8.0 if self._scrubbing else 6.0

        clip = QPainterPath()
        clip.addRoundedRect(track_rect, radius, radius)

        strip_pm = self._get_strip_pixmap(track_rect.width(), track_rect.height(), radius)
        p.drawPixmap(track_rect.topLeft(), strip_pm)

        play_x = track_rect.left() + frac * track_rect.width()
        unplayed = QRectF(play_x, track_rect.top(), max(0.0, track_rect.right() - play_x), track_rect.height())
        if unplayed.width() > 0.5:
            p.save()
            p.setClipPath(clip)
            p.fillRect(unplayed, QColor(0, 0, 0, 74 if self._scrubbing else 112))
            p.restore()

        p.setPen(QPen(QColor(255, 255, 255, 165 if self._scrubbing else 46), 1.4 if self._scrubbing else 1.0))
        p.setBrush(Qt.BrushStyle.NoBrush)
        p.drawPath(clip)

        # Hover hairline
        if self._hover_frac is not None and not self._scrubbing:
            hx = max(track_rect.left() + 1.0, min(track_rect.right() - 1.0, track_rect.left() + self._hover_frac * track_rect.width()))
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(QColor(255, 255, 255, 165))
            p.drawRoundedRect(QRectF(hx - 0.75, track_rect.top() + 2.0, 1.5, track_rect.height() - 4.0), 0.75, 0.75)

        # Crisp Apple Photos white vertical playhead bar with dark drop halo
        bar_w = 3.5 if self._scrubbing else 2.5
        bar_h = track_rect.height() + (6.0 if self._scrubbing else 2.0)
        bx = max(track_rect.left(), min(track_rect.right() - bar_w, play_x - bar_w * 0.5))
        by = (h_total - bar_h) * 0.5
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor(0, 0, 0, 145))
        p.drawRoundedRect(QRectF(bx - 0.6, by - 0.4, bar_w + 1.2, bar_h + 1.2), (bar_w + 1.2) * 0.5, (bar_w + 1.2) * 0.5)
        p.setBrush(QColor(255, 255, 255, 250))
        p.drawRoundedRect(QRectF(bx, by, bar_w, bar_h), bar_w * 0.5, bar_w * 0.5)


class _VolumeSlider(QWidget):
    """Compact anti-aliased horizontal volume slider (0.0..1.0)."""

    volume_changed = Signal(float)

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setFixedSize(64, 24)
        self.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setMouseTracking(True)
        self._value: float = 1.0
        self._muted: bool = False
        self._hovered: bool = False
        self._dragging: bool = False

    def value(self) -> float:
        return self._value

    def set_state(self, volume: float, muted: bool) -> None:
        self._value = max(0.0, min(1.0, float(volume)))
        self._muted = bool(muted)
        self.setToolTip(f"音量 {int(round(self._value * 100))}%（拖动或滚轮调节）")
        self.update()

    def _emit_at(self, x: float) -> None:
        pad = 6.0
        usable = max(1.0, float(self.width()) - pad * 2.0)
        frac = max(0.0, min(1.0, (x - pad) / usable))
        self._value = frac
        self._muted = frac <= 0.001
        self.setToolTip(f"音量 {int(round(frac * 100))}%（拖动或滚轮调节）")
        self.volume_changed.emit(frac)
        self.update()

    def enterEvent(self, event) -> None:
        self._hovered = True
        self.update()
        super().enterEvent(event)

    def leaveEvent(self, event) -> None:
        self._hovered = False
        self.update()
        super().leaveEvent(event)

    def mousePressEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self._dragging = True
            self._emit_at(float(event.position().x()))
            event.accept()
            return
        super().mousePressEvent(event)

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        if self._dragging and (event.buttons() & Qt.MouseButton.LeftButton):
            self._emit_at(float(event.position().x()))
            event.accept()
            return
        super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton and self._dragging:
            self._dragging = False
            self.update()
            event.accept()
            return
        super().mouseReleaseEvent(event)

    def wheelEvent(self, event) -> None:
        delta = event.angleDelta().y()
        if delta != 0:
            step = 0.05 if delta > 0 else -0.05
            new_val = max(0.0, min(1.0, self._value + step))
            self._value = new_val
            self._muted = new_val <= 0.001
            self.setToolTip(f"音量 {int(round(new_val * 100))}%（拖动或滚轮调节）")
            self.volume_changed.emit(new_val)
            self.update()
            event.accept()
            return
        super().wheelEvent(event)

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        pad = 6.0
        usable = max(4.0, float(self.width()) - pad * 2.0)
        cy = float(self.height()) * 0.5
        track_h = 4.0
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor(255, 255, 255, 42))
        p.drawRoundedRect(QRectF(pad, cy - track_h * 0.5, usable, track_h), 2.0, 2.0)

        shown = 0.0 if self._muted else self._value
        fill_w = usable * shown
        if fill_w > 0.5:
            p.setBrush(QColor(10, 132, 255, 235))
            p.drawRoundedRect(QRectF(pad, cy - track_h * 0.5, fill_w, track_h), 2.0, 2.0)

        knob_x = pad + fill_w
        r = 5.2 if (self._hovered or self._dragging) else 4.2
        p.setBrush(QColor(255, 255, 255, 245 if not self._muted else 185))
        p.drawEllipse(QPointF(knob_x, cy), r, r)


class _VolumePopup(QWidget):
    """Compact frosted volume popover for narrow / portrait video control bars."""

    mute_toggled = Signal()
    volume_changed = Signal(float)
    closed = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent, Qt.WindowType.Popup | Qt.WindowType.FramelessWindowHint)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        lay = QHBoxLayout(self)
        lay.setContentsMargins(10, 6, 10, 6)
        lay.setSpacing(6)
        self.btn_mute = IconButton("volume_on", "静音 / 取消静音", 24, 14)
        self.btn_mute.clicked.connect(self.mute_toggled.emit)
        lay.addWidget(self.btn_mute)
        self.slider = _VolumeSlider(self)
        self.slider.setFixedSize(96, 22)
        self.slider.volume_changed.connect(self.volume_changed.emit)
        lay.addWidget(self.slider)
        self.lbl_pct = QLabel("100%")
        self.lbl_pct.setFixedWidth(34)
        self.lbl_pct.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        self.lbl_pct.setStyleSheet("font-size: 10px; color: #CBD5E1; background: transparent; font-family: Consolas, monospace;")
        lay.addWidget(self.lbl_pct)
        self.adjustSize()

    def set_state(self, volume: float, muted: bool) -> None:
        v = max(0.0, min(1.0, float(volume)))
        is_muted = bool(muted) or v <= 0.001
        self.btn_mute.set_icon_name("volume_off" if is_muted else "volume_on")
        self.slider.set_state(v, bool(muted))
        self.lbl_pct.setText(f"{0 if is_muted else int(round(v * 100))}%")

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        paint_frosted_panel(self, p, radius=10.0, tint=QColor(15, 16, 22, 232), border_alpha=44)

    def hideEvent(self, event) -> None:
        super().hideEvent(event)
        self.closed.emit()


class VideoControlBar(QWidget):
    """Obsidian frosted floating control bar with Apple Photos expandable filmstrip scrubber."""

    live_toggled = Signal()
    play_pause_clicked = Signal()
    step_seconds_requested = Signal(float)
    step_frames_requested = Signal(int)
    scrub_pressed = Signal(int)
    scrub_moved = Signal(int, int)
    scrub_finished = Signal(int)
    scrubbing_changed = Signal(bool)
    hover_preview_requested = Signal(int, int)
    hover_preview_cleared = Signal()
    rate_changed = Signal(float)
    mute_toggled = Signal()
    volume_changed = Signal(float)
    capture_frame_requested = Signal(str)  # "save", "copy", "pin"
    convert_requested = Signal()
    info_requested = Signal()
    compare_requested = Signal()
    filmstrip_requested = Signal()
    fullscreen_requested = Signal()
    settings_requested = Signal()
    menu_visibility_changed = Signal(bool)
    layout_changed = Signal()

    @staticmethod
    def should_use_compact(canvas_w: int, is_portrait: bool) -> bool:
        return bool(is_portrait) or int(canvas_w) < 780

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setObjectName("VideoControlBar")
        self.setStyleSheet("QWidget#VideoControlBar { background: transparent; border: none; }")
        self.setFixedHeight(46)

        lay = QHBoxLayout(self)
        lay.setContentsMargins(11, 5, 11, 5)
        lay.setSpacing(4)

        self.btn_live = SmoothButton(
            "LIVE",
            radius=7.0,
            bg=QColor(245, 158, 11, 38),
            hover_bg=QColor(245, 158, 11, 70),
            pressed_bg=QColor(245, 158, 11, 100),
            border=QColor(245, 158, 11, 135),
            text_color=QColor("#FCD34D"),
            hover_text_color=QColor("#FEF3C7"),
            font_size=11,
            font_weight=QFont.Weight.Bold,
            pad_x=9,
            pad_y=3,
        )
        self.btn_live.setToolTip("播放 / 切换实况动态画面 (Space)")
        self.btn_live.setFixedHeight(26)
        self.btn_live.clicked.connect(self.live_toggled.emit)
        self.btn_live.hide()
        lay.addWidget(self.btn_live)

        self.btn_b5 = self._step_btn("-5s", "后退 5 秒", lambda: self.step_seconds_requested.emit(-5.0))
        self.btn_b1 = self._step_btn("-1s", "后退 1 秒 (Shift+←)", lambda: self.step_seconds_requested.emit(-1.0))
        self.btn_f_prev = self._step_btn("-1帧", "上一帧 ([)", lambda: self.step_frames_requested.emit(-1))
        self.btn_play = IconButton("play", "播放 / 暂停 (Space)", 28, 15)
        self.btn_play.clicked.connect(self.play_pause_clicked.emit)
        self.btn_f_next = self._step_btn("+1帧", "下一帧 (])", lambda: self.step_frames_requested.emit(1))
        self.btn_f1 = self._step_btn("+1s", "前进 1 秒 (Shift+→)", lambda: self.step_seconds_requested.emit(1.0))
        self.btn_f5 = self._step_btn("+5s", "前进 5 秒", lambda: self.step_seconds_requested.emit(5.0))

        self._left_step_btns = (self.btn_b5, self.btn_b1, self.btn_f_prev, self.btn_f_next, self.btn_f1, self.btn_f5)
        for w in (self.btn_b5, self.btn_b1, self.btn_f_prev, self.btn_play, self.btn_f_next, self.btn_f1, self.btn_f5):
            lay.addWidget(w)

        self.scrubber = VideoScrubberWidget(self)
        self.scrubber.scrub_pressed.connect(self.scrub_pressed.emit)
        self.scrubber.scrub_moved.connect(self._on_scrub_moved)
        self.scrubber.scrub_finished.connect(self._on_scrub_finished)
        self.scrubber.scrubbing_changed.connect(self._on_scrubbing_changed)
        self.scrubber.hover_preview_requested.connect(self._on_hover_preview)
        self.scrubber.hover_preview_cleared.connect(self.hover_preview_cleared.emit)
        lay.addWidget(self.scrubber, 1)

        self.lbl_time = QLabel("00:00.00 / 00:00.00 · 帧 0/0")
        self.lbl_time.setMinimumWidth(168)
        self.lbl_time.setStyleSheet(
            "font-size: 11px; color: #CBD5E1; background: transparent; font-family: Consolas, monospace; padding: 0 4px;"
        )
        lay.addWidget(self.lbl_time)

        self._rate = 1.0
        self.btn_rate = self._step_btn("1x", "切换倍速", self._cycle_rate)
        self.btn_rate.setFixedWidth(36)
        lay.addWidget(self.btn_rate)

        self.btn_mute = IconButton("volume_on", "静音 / 取消静音", 28, 15)
        self.btn_mute.clicked.connect(self._on_mute_clicked)
        lay.addWidget(self.btn_mute)

        self.volume_slider = _VolumeSlider(self)
        self.volume_slider.volume_changed.connect(self.volume_changed.emit)
        lay.addWidget(self.volume_slider)

        self.btn_capture = SmoothButton(
            "截帧",
            radius=8.0,
            bg=QColor(10, 132, 255, 210),
            hover_bg=QColor("#1E90FF"),
            pressed_bg=QColor("#0070E0"),
            text_color=QColor("#FFFFFF"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=11,
            font_weight=QFont.Weight.DemiBold,
            pad_x=10,
            pad_y=3,
            icon_gap=5,
        )
        self._refresh_capture_btn()
        self.btn_capture.setToolTip("截取当前画面帧（左键直接保存 PNG，右键选复制/贴图）")
        self.btn_capture.setFixedHeight(28)
        self.btn_capture.clicked.connect(lambda: self.capture_frame_requested.emit("save"))
        self.btn_capture.setContextMenuPolicy(Qt.ContextMenuPolicy.CustomContextMenu)
        self.btn_capture.customContextMenuRequested.connect(self._show_capture_menu)
        lay.addWidget(self.btn_capture)

        self.btn_convert = self._step_btn("转换", "转换当前视频 / 实况为 GIF、MP4、帧图等", self.convert_requested.emit)
        self.btn_convert.setFixedWidth(44)
        lay.addWidget(self.btn_convert)

        self.btn_more = self._step_btn("···", "更多视频控制（跳秒 / 逐帧 / 倍速 / 截帧 / 转换）", self._show_more_menu)
        self.btn_more.setFixedWidth(32)
        self.btn_more.hide()
        lay.addWidget(self.btn_more)

        self._right_extra_btns = (self.btn_rate, self.volume_slider, self.btn_capture, self.btn_convert)

        self._fps = 30.0
        self._duration_ms = 0
        self._last_pos_ms = 0
        self._total_frames = 1
        self._compact = False
        self._compact_initialized = False
        self._volume_popup: _VolumePopup | None = None
        self._is_scrubbing = False
        self._anim_progress = 0.0
        self._stretch_anim = QVariantAnimation(self)
        self._stretch_anim.setDuration(220)
        self._stretch_anim.setEasingCurve(QEasingCurve.Type.OutCubic)
        self._stretch_anim.valueChanged.connect(self._on_anim_value)
        self.set_live_state(is_live=False, active=False)

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        paint_frosted_panel(self, p, radius=14.0, tint=QColor(12, 13, 17, 184), border_alpha=34)

    def _sync_control_visibility(self) -> None:
        show_full = (not self._is_scrubbing) and (not self._compact)
        for w in self._left_step_btns:
            w.setVisible(show_full)
        for w in self._right_extra_btns:
            w.setVisible(show_full)
        self.btn_mute.setVisible(not self._is_scrubbing)
        self.btn_more.setVisible(self._compact and not self._is_scrubbing)

    def set_compact_mode(self, compact: bool) -> None:
        compact = bool(compact)
        if self._compact_initialized and self._compact == compact:
            return
        self._compact_initialized = True
        self._compact = compact
        if not compact and self._volume_popup is not None and self._volume_popup.isVisible():
            self._volume_popup.hide()
        self.scrubber.set_slim_mode(compact)
        lay = self.layout()
        if lay is not None:
            if compact:
                lay.setContentsMargins(8, 4, 8, 4)
            else:
                lay.setContentsMargins(11, 5, 11, 5)
        self.lbl_time.setMinimumWidth(0 if compact else 168)
        if not self._is_scrubbing:
            self.setFixedHeight(38 if compact else 46)
        self._sync_control_visibility()
        self._update_label(self._last_pos_ms)

    def _on_mute_clicked(self) -> None:
        if not self._compact:
            self.mute_toggled.emit()
            return
        if self._volume_popup is None:
            self._volume_popup = _VolumePopup(self)
            self._volume_popup.mute_toggled.connect(self.mute_toggled.emit)
            self._volume_popup.volume_changed.connect(self.volume_changed.emit)
            self._volume_popup.closed.connect(lambda: self.menu_visibility_changed.emit(False))
        cur_muted = self.btn_mute.toolTip().startswith("已静音")
        self._volume_popup.set_state(self.volume_slider.value(), cur_muted)
        self._volume_popup.adjustSize()
        top_left = self.btn_mute.mapToGlobal(QPoint(self.btn_mute.width() // 2 - self._volume_popup.width() // 2, -self._volume_popup.height() - 6))
        self._volume_popup.move(top_left)
        self.menu_visibility_changed.emit(True)
        self._volume_popup.show()
        self._volume_popup.raise_()

    def _show_more_menu(self) -> None:
        menu = QMenu(self)
        m_step = menu.addMenu("跳秒与逐帧")
        m_step.addAction("后退 5 秒", lambda: self.step_seconds_requested.emit(-5.0))
        m_step.addAction("后退 1 秒 (Shift+←)", lambda: self.step_seconds_requested.emit(-1.0))
        m_step.addAction("上一帧 ([)", lambda: self.step_frames_requested.emit(-1))
        m_step.addAction("下一帧 (])", lambda: self.step_frames_requested.emit(1))
        m_step.addAction("前进 1 秒 (Shift+→)", lambda: self.step_seconds_requested.emit(1.0))
        m_step.addAction("前进 5 秒", lambda: self.step_seconds_requested.emit(5.0))

        m_rate = menu.addMenu(f"播放倍速 ({self._rate:g}x)")
        for r in (0.5, 1.0, 1.5, 2.0):
            prefix = "✓  " if abs(self._rate - r) < 0.01 else "    "
            m_rate.addAction(f"{prefix}{r:g}x", lambda _c=False, rate=r: self._apply_rate(rate))

        m_cap = menu.addMenu("截取当前帧")
        m_cap.addAction("保存当前帧为 PNG / JPG…", lambda: self.capture_frame_requested.emit("save"))
        m_cap.addAction("复制当前帧到剪贴板", lambda: self.capture_frame_requested.emit("copy"))
        m_cap.addAction("将当前帧贴图到桌面", lambda: self.capture_frame_requested.emit("pin"))

        menu.addAction("转换 / 导出视频…", self.convert_requested.emit)
        menu.addSeparator()
        menu.addAction("A/B 对比 (B)", self.compare_requested.emit)
        menu.addAction("媒体信息 (I)", self.info_requested.emit)
        menu.addAction("底部缩略图 (T)", self.filmstrip_requested.emit)
        menu.addAction("全屏 (F)", self.fullscreen_requested.emit)
        menu.addAction("偏好设置 (,)", self.settings_requested.emit)

        self.menu_visibility_changed.emit(True)
        try:
            pos = self.btn_more.mapToGlobal(QPoint(0, -menu.sizeHint().height() - 4))
            menu.exec(pos)
        finally:
            self.menu_visibility_changed.emit(False)

    def _apply_rate(self, rate: float) -> None:
        self._rate = float(rate)
        self.btn_rate.setText(f"{self._rate:g}x")
        self.rate_changed.emit(self._rate)

    def _on_anim_value(self, val) -> None:
        t = max(0.0, min(1.0, float(val)))
        self._anim_progress = t
        base_h = 38.0 if self._compact else 46.0
        self.setFixedHeight(int(round(base_h + 18.0 * t)))
        if self._compact:
            self.scrubber.set_track_height(20.0 + 20.0 * t)
        else:
            self.scrubber.set_track_height(26.0 + 18.0 * t)
        self.layout_changed.emit()

    def _on_scrubbing_changed(self, active: bool) -> None:
        self._is_scrubbing = bool(active)
        self._sync_control_visibility()
        self._stretch_anim.stop()
        self._stretch_anim.setStartValue(self._anim_progress)
        self._stretch_anim.setEndValue(1.0 if active else 0.0)
        self._stretch_anim.start()
        self.scrubbing_changed.emit(active)
        self.layout_changed.emit()

    def _on_scrub_moved(self, pos_ms: int, anchor_x_in_scrubber: int) -> None:
        self._update_label(pos_ms)
        mapped = self.scrubber.mapToParent(QPointF(float(anchor_x_in_scrubber), 0.0))
        self.scrub_moved.emit(pos_ms, int(round(mapped.x())))

    def _on_scrub_finished(self, pos_ms: int) -> None:
        self._update_label(pos_ms)
        self.scrub_finished.emit(pos_ms)

    def _on_hover_preview(self, pos_ms: int, anchor_x_in_scrubber: int) -> None:
        mapped = self.scrubber.mapToParent(QPointF(float(anchor_x_in_scrubber), 0.0))
        self.hover_preview_requested.emit(pos_ms, int(round(mapped.x())))

    def target_width(self, canvas_w: int) -> int:
        if self._compact:
            base_w = min(460, max(320, canvas_w - 24))
            max_w = min(620, max(320, canvas_w - 24))
            return int(round(base_w + (max_w - base_w) * self._anim_progress))
        base_w = min(max(self.sizeHint().width(), 880), max(380, canvas_w - 28))
        max_w = min(1120, max(380, canvas_w - 28))
        return int(round(base_w + (max_w - base_w) * self._anim_progress))

    def frame_number_for_ms(self, pos_ms: int) -> int:
        if self._duration_ms <= 0:
            return 1
        return min(self._total_frames, max(1, int(round((max(0, pos_ms) / 1000.0) * self._fps)) + 1))

    def playhead_x_in_parent(self, pos_ms: int) -> int:
        sx = self.scrubber.playhead_x(pos_ms)
        pt = self.scrubber.mapTo(self.parentWidget(), QPointF(float(sx), 0.0))
        return int(round(pt.x()))

    def _refresh_capture_btn(self) -> None:
        self.btn_capture.setIcon(get_icon("camera", "#FFFFFF", 14))

    @staticmethod
    def _step_btn(label: str, tip: str, cb) -> QPushButton:
        b = SmoothButton(
            label,
            radius=7.0,
            bg=QColor(255, 255, 255, 16),
            hover_bg=QColor(255, 255, 255, 36),
            pressed_bg=QColor(255, 255, 255, 50),
            border=QColor(255, 255, 255, 26),
            hover_border=QColor(255, 255, 255, 44),
            text_color=QColor("#E2E8F0"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=11,
            font_weight=QFont.Weight.Medium,
            pad_x=7,
            pad_y=3,
        )
        b.setToolTip(tip)
        b.setFixedHeight(26)
        b.clicked.connect(cb)
        return b

    def _cycle_rate(self) -> None:
        rates = [0.5, 1.0, 1.5, 2.0]
        idx = (rates.index(self._rate) + 1) % len(rates) if self._rate in rates else 1
        self._rate = rates[idx]
        self.btn_rate.setText(f"{self._rate:g}x")
        self.rate_changed.emit(self._rate)

    def _show_capture_menu(self, pos) -> None:
        menu = QMenu(self)
        menu.addAction("保存当前帧为 PNG / JPG…", lambda: self.capture_frame_requested.emit("save"))
        menu.addAction("复制当前帧到剪贴板", lambda: self.capture_frame_requested.emit("copy"))
        menu.addAction("将当前帧贴图到桌面", lambda: self.capture_frame_requested.emit("pin"))
        menu.exec(self.btn_capture.mapToGlobal(pos))

    def _update_label(self, pos_ms: int) -> None:
        self._last_pos_ms = max(0, int(pos_ms))
        if self._compact:
            self.lbl_time.setText(f"{_fmt_ms_short(self._last_pos_ms)} / {_fmt_ms_short(self._duration_ms)}")
        else:
            cur_frame = self.frame_number_for_ms(self._last_pos_ms)
            self.lbl_time.setText(
                f"{_fmt_ms(self._last_pos_ms)} / {_fmt_ms(self._duration_ms)} · 帧 {cur_frame}/{max(1, self._total_frames)}"
            )

    def configure(self, duration_ms: int, fps: float, frame_count: int, is_live: bool = False) -> None:
        self._duration_ms = max(0, int(duration_ms))
        self._fps = max(1.0, float(fps or 30.0))
        self._total_frames = max(1, int(frame_count or 1))
        self.scrubber.set_duration_ms(self._duration_ms)
        self.scrubber.set_position_ms(0)
        self._update_label(0)
        self.set_live_state(is_live=is_live, active=False)

    def clear_filmstrip(self) -> None:
        self.scrubber.clear_filmstrip()

    def set_filmstrip_slot(self, slot_idx: int, qimg: QImage) -> None:
        self.scrubber.set_filmstrip_slot(slot_idx, qimg)

    def filmstrip_fallback(self, time_ms: int) -> QImage | None:
        return self.scrubber.filmstrip_fallback(time_ms)

    def set_live_state(self, is_live: bool, active: bool) -> None:
        self.btn_live.setVisible(is_live)
        if active:
            self.btn_live.set_palette(
                bg=QColor("#F59E0B"),
                hover_bg=QColor("#FBBF24"),
                pressed_bg=QColor("#D97706"),
                border=None,
                text_color=QColor("#111111"),
                hover_text_color=QColor("#111111"),
            )
        else:
            self.btn_live.set_palette(
                bg=QColor(245, 158, 11, 38),
                hover_bg=QColor(245, 158, 11, 70),
                pressed_bg=QColor(245, 158, 11, 100),
                border=QColor(245, 158, 11, 135),
                text_color=QColor("#FCD34D"),
                hover_text_color=QColor("#FEF3C7"),
            )

    def set_playing(self, playing: bool) -> None:
        self.btn_play.set_icon_name("pause" if playing else "play")

    def set_volume(self, volume: float, muted: bool) -> None:
        v = max(0.0, min(1.0, float(volume)))
        is_muted = bool(muted) or v <= 0.001
        self.btn_mute.set_icon_name("volume_off" if is_muted else "volume_on")
        self.btn_mute.setToolTip("已静音（点击取消静音）" if is_muted else f"音量 {int(round(v * 100))}%（点击静音）")
        self.volume_slider.set_state(v, bool(muted))
        if self._volume_popup is not None:
            self._volume_popup.set_state(v, bool(muted))

    def set_muted(self, muted: bool) -> None:
        self.set_volume(self.volume_slider.value(), muted)

    def set_position(self, pos_ms: int) -> None:
        self.scrubber.set_position_ms(pos_ms)
        if not self._is_scrubbing and not self.scrubber._is_pressing:
            self._update_label(pos_ms)
