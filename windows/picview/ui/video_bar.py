"""Floating frosted playback & frame-stepping control bar for Videos and Live Photos."""

from __future__ import annotations

from PySide6.QtCore import Qt, Signal
from PySide6.QtWidgets import (
    QHBoxLayout,
    QLabel,
    QMenu,
    QPushButton,
    QSlider,
    QWidget,
)

from .overlays import IconButton
from .theme import make_glass_panel_style


def _fmt_ms(ms: int) -> str:
    sec = max(0.0, ms / 1000.0)
    m = int(sec // 60)
    s = sec % 60.0
    return f"{m:02d}:{s:05.2f}"


class VideoControlBar(QWidget):
    """Dark frosted floating control bar for Videos & Live Photos (play, step frame/sec, capture, convert)."""

    live_toggled = Signal()
    play_pause_clicked = Signal()
    step_seconds_requested = Signal(float)
    step_frames_requested = Signal(int)
    seek_requested = Signal(int)  # ms
    rate_changed = Signal(float)
    mute_toggled = Signal()
    capture_frame_requested = Signal(str)  # "save", "copy", "pin"
    convert_requested = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        self.setObjectName("VideoControlBar")
        self.setStyleSheet(f"QWidget#VideoControlBar {{ {make_glass_panel_style(radius=14, alpha=228)} }}")
        self.setFixedHeight(44)

        lay = QHBoxLayout(self)
        lay.setContentsMargins(10, 5, 10, 5)
        lay.setSpacing(4)

        self.btn_live = QPushButton("LIVE")
        self.btn_live.setCursor(Qt.CursorShape.PointingHandCursor)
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

        for w in (self.btn_b5, self.btn_b1, self.btn_f_prev, self.btn_play, self.btn_f_next, self.btn_f1, self.btn_f5):
            lay.addWidget(w)

        self.slider = QSlider(Qt.Orientation.Horizontal)
        self.slider.setMinimumWidth(120)
        self.slider.setRange(0, 1000)
        self.slider.sliderMoved.connect(self._on_slider_moved)
        self.slider.sliderReleased.connect(lambda: self.seek_requested.emit(self.slider.value()))
        lay.addWidget(self.slider, 1)

        self.lbl_time = QLabel("00:00.00 / 00:00.00 · 帧 0/0")
        self.lbl_time.setStyleSheet(
            "font-size: 11px; color: #CBD5E1; background: transparent; font-family: Consolas, monospace; padding: 0 4px;"
        )
        lay.addWidget(self.lbl_time)

        self._rate = 1.0
        self.btn_rate = self._step_btn("1x", "切换倍速", self._cycle_rate)
        self.btn_rate.setFixedWidth(36)
        lay.addWidget(self.btn_rate)

        self.btn_mute = IconButton("volume_on", "静音 / 取消静音", 28, 15)
        self.btn_mute.clicked.connect(self.mute_toggled.emit)
        lay.addWidget(self.btn_mute)

        self.btn_capture = QPushButton(" 截帧")
        self.btn_capture.setIcon(self.btn_play.icon())
        self._refresh_capture_btn()
        self.btn_capture.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_capture.setToolTip("截取当前画面帧（左键直接保存 PNG，右键选复制/贴图）")
        self.btn_capture.setFixedHeight(28)
        self.btn_capture.setStyleSheet(
            """
            QPushButton {
                background: rgba(10, 132, 255, 190);
                border: none; border-radius: 8px;
                padding: 0 10px; color: #FFF; font-size: 11px; font-weight: 600;
            }
            QPushButton:hover { background: #1E90FF; }
            """
        )
        self.btn_capture.clicked.connect(lambda: self.capture_frame_requested.emit("save"))
        self.btn_capture.setContextMenuPolicy(Qt.ContextMenuPolicy.CustomContextMenu)
        self.btn_capture.customContextMenuRequested.connect(self._show_capture_menu)
        lay.addWidget(self.btn_capture)

        self.btn_convert = self._step_btn("转换", "转换当前视频 / 实况为 GIF、MP4、帧图等", self.convert_requested.emit)
        self.btn_convert.setFixedWidth(44)
        lay.addWidget(self.btn_convert)

        self._fps = 30.0
        self._duration_ms = 0
        self._total_frames = 1
        self._updating = False
        self.set_live_state(is_live=False, active=False)

    def _refresh_capture_btn(self) -> None:
        from .theme import get_icon

        self.btn_capture.setIcon(get_icon("camera", "#FFFFFF", 14))

    @staticmethod
    def _step_btn(label: str, tip: str, cb) -> QPushButton:
        b = QPushButton(label)
        b.setCursor(Qt.CursorShape.PointingHandCursor)
        b.setToolTip(tip)
        b.setFixedHeight(26)
        b.setStyleSheet(
            """
            QPushButton {
                background: rgba(255, 255, 255, 16);
                border: 1px solid rgba(255, 255, 255, 20);
                border-radius: 7px;
                padding: 0 7px;
                color: #E2E8F0;
                font-size: 11px;
                font-weight: 500;
            }
            QPushButton:hover { background: rgba(255, 255, 255, 32); color: #FFF; }
            """
        )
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

    def _on_slider_moved(self, val: int) -> None:
        if not self._updating:
            self._update_label(val)
            self.seek_requested.emit(val)

    def _update_label(self, pos_ms: int) -> None:
        cur_frame = min(self._total_frames, max(1, int(round((pos_ms / 1000.0) * self._fps)) + 1)) if self._duration_ms > 0 else 1
        self.lbl_time.setText(
            f"{_fmt_ms(pos_ms)} / {_fmt_ms(self._duration_ms)} · 帧 {cur_frame}/{max(1, self._total_frames)}"
        )

    def configure(self, duration_ms: int, fps: float, frame_count: int, is_live: bool = False) -> None:
        self._duration_ms = max(0, int(duration_ms))
        self._fps = max(1.0, float(fps or 30.0))
        self._total_frames = max(1, int(frame_count or 1))
        self._updating = True
        self.slider.setRange(0, max(1, self._duration_ms))
        self.slider.setValue(0)
        self._updating = False
        self._update_label(0)
        self.set_live_state(is_live=is_live, active=False)

    def set_live_state(self, is_live: bool, active: bool) -> None:
        self.btn_live.setVisible(is_live)
        if active:
            self.btn_live.setStyleSheet(
                "QPushButton { background: #F59E0B; border: none; border-radius: 7px; padding: 0 9px; color: #111; font-size: 11px; font-weight: 700; }"
            )
        else:
            self.btn_live.setStyleSheet(
                "QPushButton { background: rgba(245, 158, 11, 36); border: 1px solid rgba(245, 158, 11, 130); border-radius: 7px; padding: 0 9px; color: #FCD34D; font-size: 11px; font-weight: 700; }"
            )

    def set_playing(self, playing: bool) -> None:
        self.btn_play.set_icon_name("pause" if playing else "play")

    def set_muted(self, muted: bool) -> None:
        self.btn_mute.set_icon_name("volume_off" if muted else "volume_on")

    def set_position(self, pos_ms: int) -> None:
        if not self.slider.isSliderDown():
            self._updating = True
            self.slider.setValue(max(0, min(self._duration_ms, int(pos_ms))))
            self._updating = False
        self._update_label(pos_ms)
