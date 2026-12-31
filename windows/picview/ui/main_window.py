"""Main frameless minimalist window orchestrating all WhiteSee features with fast startup & PotPlayer-style auto-hide."""

from __future__ import annotations

import ctypes
import ctypes.wintypes
import os
import sys
import time
from pathlib import Path
from typing import TYPE_CHECKING

from PySide6.QtCore import (
    QEasingCurve,
    QEvent,
    QPoint,
    QPointF,
    QPropertyAnimation,
    QRect,
    QRectF,
    QSize,
    Qt,
    QThread,
    QTimer,
    QUrl,
    Signal,
)
from PySide6.QtGui import (
    QColor,
    QDragEnterEvent,
    QDropEvent,
    QGuiApplication,
    QImage,
    QKeyEvent,
    QMouseEvent,
    QPainter,
    QPen,
    QPixmap,
    QTransform,
)
from PySide6.QtWidgets import (
    QApplication,
    QFileDialog,
    QGraphicsOpacityEffect,
    QInputDialog,
    QLineEdit,
    QMenu,
    QMessageBox,
    QWidget,
)

from .. import __version__
from ..core.config import (
    ConfigManager,
    DoubleClickAction,
    OpeningMode,
    SortMode,
    WindowStrategy,
)
from ..core.folder_scanner import (
    build_file_dialog_filter,
    find_first_media_in_folder,
    is_supported_image,
    is_video_file,
    scan_folder,
)
from ..core.image_loader import ImageCacheManager, LoadedImage, load_image_sync
from ..core.win_integration import (
    apply_windows_dwm_style,
    is_windows_11,
    move_to_recycle_bin,
    reveal_in_explorer,
)
from .canvas import ImageCanvas
from .overlays import (
    AnimControlBar,
    EdgeNavButton,
    FloatingTitleBar,
    FloatingToolBar,
    ToastHUD,
)
from .theme import get_app_icon

if TYPE_CHECKING:
    from ..core.media_engine import VideoMeta, VideoScrubEngine
    from ..core.ocr_engine import AsyncOcrRunner, OcrResult
    from .crop_bar import CropControlBar
    from .filmstrip import FilmstripBar
    from .gallery import GalleryView
    from .info_panel import InfoPanel
    from .ocr_dialog import OcrFloatingPanel
    from .pin_window import PinImageWindow, PinNoteWindow
    from .update_dialog import UpdateCheckThread
    from .video_bar import VideoControlBar, VideoPreviewPopup


class _MONITORINFO(ctypes.Structure):
    _fields_ = [
        ("cbSize", ctypes.wintypes.DWORD),
        ("rcMonitor", ctypes.wintypes.RECT),
        ("rcWork", ctypes.wintypes.RECT),
        ("dwFlags", ctypes.wintypes.DWORD),
    ]


class _FolderScanWorker(QThread):
    """Background folder indexer so opening large nested directories stays responsive."""

    finished_scan = Signal(int, str, list)

    def __init__(
        self,
        gen: int,
        folder: str,
        recursive: bool,
        sort_mode: str,
        descending: bool,
        parent: QWidget | None = None,
    ) -> None:
        super().__init__(parent)
        self.gen = gen
        self.folder = folder
        self.recursive = recursive
        self.sort_mode = sort_mode
        self.descending = descending

    def run(self) -> None:
        files = scan_folder(
            self.folder,
            recursive=self.recursive,
            sort_mode=self.sort_mode,
            descending=self.descending,
        )
        self.finished_scan.emit(self.gen, self.folder, files)


class _VideoCompatWorker(QThread):
    """Background PyAV remux/transcode fallback for exotic video containers on Windows."""

    ready = Signal(int, str, str)

    def __init__(
        self,
        gen: int,
        orig_path: str,
        force_transcode: bool = False,
        parent: QWidget | None = None,
    ) -> None:
        super().__init__(parent)
        self.gen = gen
        self.orig_path = orig_path
        self.force_transcode = bool(force_transcode)

    def run(self) -> None:
        from ..core.media_engine import prepare_compatible_playback_mp4

        out = prepare_compatible_playback_mp4(self.orig_path, force_transcode=self.force_transcode) or ""
        self.ready.emit(self.gen, self.orig_path, out)


def _video_frame_to_qimage(frame) -> QImage:
    """Convert a QVideoFrame to QImage with explicit map fallback and orientation metadata applied."""
    if frame is None or not frame.isValid():
        return QImage()
    qimg = frame.toImage()
    if qimg.isNull():
        mapped = False
        clone = None
        try:
            from PySide6.QtMultimedia import QVideoFrame

            clone = QVideoFrame(frame)
            if clone.map(QVideoFrame.MapMode.ReadOnly):
                mapped = True
                qimg = clone.toImage()
        except Exception:
            qimg = QImage()
        finally:
            if mapped and clone is not None:
                try:
                    clone.unmap()
                except Exception:
                    pass
    if qimg.isNull():
        return QImage()
    rot = 0
    try:
        if hasattr(frame, "rotation"):
            rot = frame.rotation()
        elif hasattr(frame, "rotationAngle"):
            rot = frame.rotationAngle()
        deg = int(getattr(rot, "value", rot)) % 360
    except Exception:
        deg = 0
    try:
        mirrored = bool(frame.mirrored()) if hasattr(frame, "mirrored") else False
    except Exception:
        mirrored = False
    if deg in (90, 180, 270) or mirrored:
        tr = QTransform()
        if deg in (90, 180, 270):
            tr.rotate(deg)
        if mirrored:
            tr.scale(-1.0, 1.0)
        qimg = qimg.transformed(tr, Qt.TransformationMode.FastTransformation)
    return qimg


class PicViewMainWindow(QWidget):
    """Frameless dark frosted-glass image viewer with instant startup and PotPlayer-style auto-hide toolbar."""

    spawn_new_window = Signal(str)
    window_closed = Signal(object)

    RESIZE_MARGIN = 7

    def __init__(self, config_mgr: ConfigManager, initial_path: str | None = None) -> None:
        super().__init__()
        self._cfg_mgr = config_mgr
        self._cfg = config_mgr.data
        self._cache = ImageCacheManager(max_full_items=14, max_thumb_items=450)
        self._cache.image_ready.connect(self._on_image_decoded)

        # Lazy-instantiated secondary panels (zero startup cost!)
        self._gallery: GalleryView | None = None
        self._compare_view = None
        self._compare_active: bool = False
        self._compare_session_id: int = 0
        self._pre_compare_geometry: QRect | None = None
        self._filmstrip_slider_dragging: bool = False
        self._closing: bool = False
        self._info_panel: InfoPanel | None = None
        self._filmstrip: FilmstripBar | None = None
        self._ocr_panel: OcrFloatingPanel | None = None
        self._ocr_runner: AsyncOcrRunner | None = None
        self._ocr_gen: int = 0
        self._last_ocr_gen: int = -1
        self._last_ocr_result: OcrResult | None = None
        self._ocr_panel_requested: bool = False
        self._last_context_canvas_pos: QPointF = QPointF()
        self._auto_ocr_timer = QTimer(self)
        self._auto_ocr_timer.setSingleShot(True)
        self._auto_ocr_timer.setInterval(320)
        self._auto_ocr_timer.timeout.connect(self._run_auto_ocr)
        self._anim_bar: AnimControlBar | None = None
        self._video_bar: VideoControlBar | None = None
        self._video_preview_popup: VideoPreviewPopup | None = None
        self._crop_bar: CropControlBar | None = None
        self._open_router = None

        self._media_player = None
        self._audio_output = None
        self._video_sink = None
        self._scrub_engine: VideoScrubEngine | None = None
        self._video_gen: int = 0
        self._video_scrubbing: bool = False
        self._video_bar_menu_open: bool = False
        self._was_playing_before_scrub: bool = False
        self._pending_seek_ms: int | None = None
        self._active_video_path: str | None = None
        self._live_video_path: str | None = None
        self._live_playing: bool = False
        self._active_video_meta: VideoMeta | None = None
        self._video_fallback_stage: int = 0
        self._video_null_frame_count: int = 0
        self._video_compat_worker: _VideoCompatWorker | None = None
        self._retired_compat_workers: list[_VideoCompatWorker] = []
        self._pending_video_frame = None
        self._video_present_scheduled: bool = False
        self._last_video_present_cost_ms: float = 0.0
        self._video_info_refreshed_gen: int = -1
        self._last_pos_ui_ts: float = 0.0
        self._update_thread: UpdateCheckThread | None = None
        self._startup_update_scheduled: bool = False
        self._backdrop_rev: int = -1
        self._backdrop_size: QSize = QSize()
        self._backdrop_pm: QPixmap | None = None
        self._backdrop_last_ms: float = 0.0

        self._image_list: list[str] = []
        self._current_index: int = -1
        self._current_folder: str = ""
        self._scan_gen: int = 0
        self._scan_worker: _FolderScanWorker | None = None
        self._retired_scan_workers: list[_FolderScanWorker] = []
        self._scan_target_path: str | None = None
        self._scan_notify_count: bool = False
        self._active_recursive: bool = bool(self._cfg.recursive_scan)
        self._current_path: str | None = None
        self._pending_path: str | None = None
        self._current_loaded: LoadedImage | None = None
        self._pin_windows: list[PinImageWindow] = []
        self._note_windows: list[PinNoteWindow] = []
        self._is_fullscreen: bool = False
        self._normal_geometry: QRect | None = None
        self._slideshow_active: bool = False
        self._toolbar_visible: bool = not self._cfg.auto_hide_ui
        self._temp_bar_pinned: bool = False
        self._info_panel_open: bool = False
        self._hotkey_registered: bool = False
        self._hotkey_id: int = 0x5753

        self._setup_window()
        self._setup_widgets()
        self._setup_timers_and_anims()
        self._apply_config_to_ui(skip_recent=bool(initial_path))
        self._layout_overlays()

        if initial_path:
            self.canvas.welcome.hide()
            self._open_initial_fast(initial_path)
        else:
            # Welcome page: keep titlebar visible so window controls are accessible, hide bottom toolbar in auto-hide mode
            self._set_chrome_visible(not self._cfg.auto_hide_ui, keep_titlebar=True, instant=True)
            self._refresh_welcome_recent()

    def set_open_router(self, router) -> None:
        self._open_router = router

    def get_blurred_backdrop(self) -> QPixmap | None:
        """Compute cached high-res Gaussian-blurred full-window backdrop aligned to displayed media."""
        if not self._cfg.enable_frosted_glass or not self.canvas.has_image() or self._is_gallery_visible():
            return None
        win_sz = self.size()
        has_pix = not self.canvas._transformed_pixmap.isNull()
        poster_img = (
            self._current_loaded.qimage
            if (self._current_loaded is not None and not self._current_loaded.qimage.isNull())
            else QImage()
        )
        vimg = self.canvas._video_qimage if not self.canvas._video_qimage.isNull() else poster_img
        has_vimg = self.canvas._is_video_mode and not vimg.isNull()
        if win_sz.width() < 24 or win_sz.height() < 24 or (not has_pix and not has_vimg):
            return None
        cur_rev = self.canvas._visual_rev
        now = time.monotonic()
        if self._backdrop_pm is not None and self._backdrop_size == win_sz:
            if self._backdrop_rev == cur_rev:
                return self._backdrop_pm
            if self.canvas._is_video_mode and (now - self._backdrop_last_ms) < 0.25:
                return self._backdrop_pm

        ww = float(win_sz.width())
        wh = float(win_sz.height())
        # Render backdrop at up to 768px with real Gaussian blur so large panels stay silky-smooth, not blocky.
        scale = min(0.75, 768.0 / max(ww, wh))
        w1 = max(64, int(round(ww * scale)))
        h1 = max(64, int(round(wh * scale)))
        img1 = QImage(w1, h1, QImage.Format.Format_RGBA8888)
        bg = self.canvas.get_canvas_background_color()
        img1.fill(QColor(bg.red(), bg.green(), bg.blue(), 255))

        src_sz = self.canvas._transformed_pixmap.size() if has_pix else vimg.size()
        p = QPainter(img1)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        # 1) Ambient aspect-fill cover so docked InfoPanel/Filmstrip inherit matching right/bottom hues.
        if src_sz.width() > 0 and src_sz.height() > 0:
            cov = max(float(w1) / src_sz.width(), float(h1) / src_sz.height())
            cw_cov = src_sz.width() * cov
            ch_cov = src_sz.height() * cov
            cov_rect = QRectF((w1 - cw_cov) * 0.5, (h1 - ch_cov) * 0.5, cw_cov, ch_cov)
            p.setOpacity(0.62)
            if has_pix:
                p.drawPixmap(cov_rect, self.canvas._transformed_pixmap, QRectF(self.canvas._transformed_pixmap.rect()))
            else:
                p.drawImage(cov_rect, vimg)
        # 2) Exact 1:1 displayed photo placement translated into window coords for floating overlays.
        target = self.canvas._image_rect()
        if not target.isEmpty():
            sx = w1 / ww
            sy = h1 / wh
            dst = QRectF(
                (self.canvas.x() + target.left()) * sx,
                (self.canvas.y() + target.top()) * sy,
                target.width() * sx,
                target.height() * sy,
            )
            p.setOpacity(1.0)
            if has_pix:
                p.drawPixmap(dst, self.canvas._transformed_pixmap, QRectF(self.canvas._transformed_pixmap.rect()))
            else:
                p.drawImage(dst, vimg)
        p.end()

        try:
            from PIL import Image, ImageFilter

            radius = max(14.0, round(min(w1, h1) * 0.042, 1))
            pil = Image.frombuffer(
                "RGBA",
                (w1, h1),
                bytes(img1.constBits()),
                "raw",
                "RGBA",
                img1.bytesPerLine(),
                1,
            )
            blurred = pil.filter(ImageFilter.GaussianBlur(radius=radius))
            raw = blurred.tobytes("raw", "RGBA")
            out_img = QImage(raw, w1, h1, w1 * 4, QImage.Format.Format_RGBA8888).copy()
        except Exception:
            w2 = max(32, int(round(w1 * 0.35)))
            h2 = max(32, int(round(h1 * 0.35)))
            out_img = img1.scaled(
                w2, h2, Qt.AspectRatioMode.IgnoreAspectRatio, Qt.TransformationMode.SmoothTransformation
            )
        self._backdrop_pm = QPixmap.fromImage(out_img)
        self._backdrop_rev = cur_rev
        self._backdrop_size = QSize(win_sz)
        self._backdrop_last_ms = now
        return self._backdrop_pm

    # ------------------------------------------------------------------
    # Lazy Secondary Panels (constructed on first use for sub-200ms cold start)
    # ------------------------------------------------------------------
    @property
    def gallery(self) -> "GalleryView":
        if self._gallery is None:
            from .gallery import GalleryView

            self._gallery = GalleryView(self._cache, self._cfg.gallery_thumb_size, self)
            self._gallery.hide()
            self._gallery.image_activated.connect(self._on_gallery_image_selected)
            self._gallery.close_gallery.connect(lambda: self.toggle_gallery(False))
            self._gallery.sort_changed.connect(self._on_sort_changed)
            self._gallery.recursive_changed.connect(self._on_recursive_changed)
            self._gallery.thumb_size_changed.connect(self._on_gallery_thumb_size_changed)
            self._gallery.thumb_context_requested.connect(self._show_thumb_context_menu)
            self._gallery.sync_controls(
                self._cfg.sort_mode, self._cfg.sort_descending, self._cfg.recursive_scan
            )
        return self._gallery

    @property
    def info_panel(self) -> "InfoPanel":
        if self._info_panel is None:
            from .info_panel import InfoPanel

            self._info_panel = InfoPanel(
                preferred_width=self._cfg.info_panel_width,
                histogram_expanded=self._cfg.info_histogram_expanded,
                parent=self,
            )
            self._info_panel.hide()
            self._info_panel.close_requested.connect(lambda: self.toggle_info_panel(False))
            self._info_panel.reveal_requested.connect(self._reveal_current)
            self._info_panel.copy_path_requested.connect(self._copy_current_path)
            self._info_panel.width_changed.connect(lambda _w: self._layout_overlays())
            self._info_panel.width_committed.connect(self._on_info_width_committed)
            self._info_panel.histogram_toggled.connect(self._on_info_hist_toggled)
        return self._info_panel

    @property
    def filmstrip(self) -> "FilmstripBar":
        if self._filmstrip is None:
            from .filmstrip import FilmstripBar

            self._filmstrip = FilmstripBar(self._cache, self._cfg.filmstrip_thumb_size, self)
            self._filmstrip.set_wheel_scroll_enabled(self._cfg.filmstrip_wheel_scroll)
            self._filmstrip.hide()
            self._filmstrip.index_selected.connect(self._on_filmstrip_selected)
            self._filmstrip.thumb_context_requested.connect(self._show_thumb_context_menu)
            self._filmstrip.size_changed.connect(lambda _s: self._layout_overlays())
            self._filmstrip.size_committed.connect(self._on_filmstrip_size_committed)
            self._filmstrip.slider_dragging_changed.connect(self._on_filmstrip_slider_dragging)
        return self._filmstrip

    def _on_filmstrip_slider_dragging(self, active: bool) -> None:
        self._filmstrip_slider_dragging = bool(active)
        if active:
            self._idle_timer.stop()

    def _is_compare_visible(self) -> bool:
        return bool(self._compare_active and self._compare_view is not None and self._compare_view.isVisibleTo(self))

    def _ensure_compare_view(self):
        if self._compare_view is None:
            from .compare_view import CompareWorkspace

            self._compare_view = CompareWorkspace(
                self._cache,
                wheel_scroll_enabled=self._cfg.filmstrip_wheel_scroll,
                frame_converter=_video_frame_to_qimage,
                parent=self,
            )
            self._compare_view.hide()
            self._compare_view.exit_requested.connect(self.exit_compare)
            self._compare_view.adapt_requested.connect(self._on_compare_adapt_requested)
        return self._compare_view

    def toggle_compare(self, secondary_path: str | None = None) -> None:
        if self._is_compare_visible():
            self.exit_compare()
            return
        primary = self._current_path
        if not primary and not secondary_path:
            self.show_toast("请先打开图片或视频")
            return
        if self.canvas.is_cropping() or self._is_crop_visible():
            self._cancel_crop(relayout=False)
        if self._is_gallery_visible():
            self.toggle_gallery(False)
        if self._slideshow_active:
            self.toggle_slideshow()
        if self._media_player is not None:
            self._media_player.pause()
        if not self._is_fullscreen and not self.isMaximized():
            self._pre_compare_geometry = self.geometry()
        else:
            self._pre_compare_geometry = None
        if secondary_path and os.path.normcase(os.path.normpath(secondary_path)) != os.path.normcase(os.path.normpath(primary or "")):
            path_b = os.path.normpath(secondary_path)
        elif primary and primary in self._image_list and len(self._image_list) > 1:
            idx = self._image_list.index(primary)
            path_b = self._image_list[(idx + 1) % len(self._image_list)]
        else:
            path_b = next((p for p in self._image_list if p != primary), primary or "")
        path_a = os.path.normpath(primary) if primary else path_b
        self._compare_active = True
        self._compare_session_id += 1
        cv = self._ensure_compare_view()
        cv.set_wheel_scroll_enabled(self._cfg.filmstrip_wheel_scroll)
        cv.show()
        self.toolbar.hide()
        if self._filmstrip is not None:
            self._filmstrip.hide()
        if self._video_bar is not None:
            self._video_bar.hide()
        if self._info_panel is not None:
            self._info_panel.hide()
        self.btn_edge_prev.hide()
        self.btn_edge_next.hide()
        cv.open_compare(self._image_list, path_a, path_b)
        self._layout_overlays()

    def exit_compare(self) -> None:
        if not self._compare_active:
            return
        self._compare_active = False
        self._compare_session_id += 1
        if self._compare_view is not None:
            self._compare_view.teardown()
            self._compare_view.hide()
        if self._pre_compare_geometry is not None and not self._is_fullscreen and not self.isMaximized():
            self.setGeometry(self._pre_compare_geometry)
        self._pre_compare_geometry = None
        self._sync_filmstrip_state()
        if self._active_video_path or self._live_video_path:
            self.video_bar.show()
        self._layout_overlays()
        self.canvas.refit_if_auto()
        self._focus_canvas()

    def _on_compare_adapt_requested(self, mode: str, aspect_a: float, aspect_b: float, chrome_h: int) -> None:
        if not self._compare_active or self._is_fullscreen or self.isMaximized():
            return
        from .compare_view import compute_compare_window_rect

        screen = self.screen() or QGuiApplication.primaryScreen()
        if not screen:
            return
        avail = screen.availableGeometry()
        anchor = self._pre_compare_geometry if self._pre_compare_geometry is not None else self.geometry()
        tx, ty, tw, th = compute_compare_window_rect(
            (anchor.x(), anchor.y(), anchor.width(), anchor.height()),
            (avail.x(), avail.y(), avail.width(), avail.height()),
            self.minimumWidth(),
            self.minimumHeight(),
            mode,
            aspect_a,
            aspect_b,
            self.titlebar.height() + int(chrome_h),
        )
        self.setGeometry(tx, ty, tw, th)
        self._layout_overlays()

    @property
    def ocr_panel(self) -> "OcrFloatingPanel":
        if self._ocr_panel is None:
            from .ocr_dialog import OcrFloatingPanel

            self._ocr_panel = OcrFloatingPanel(self._cfg.ocr_language, self)
            self._ocr_panel.hide()
            self._ocr_panel.rerun_requested.connect(self._run_ocr_with_lang)
            self._ocr_panel.boxes_toggled.connect(self._toggle_ocr_boxes)
            self._ocr_panel.closed.connect(self._on_ocr_closed)
            self._ocr_panel.copied_feedback.connect(self.show_toast)
        return self._ocr_panel

    @property
    def anim_bar(self) -> AnimControlBar:
        if self._anim_bar is None:
            self._anim_bar = AnimControlBar(self)
            self._anim_bar.hide()
            self._anim_bar.play_pause_clicked.connect(self.canvas.toggle_anim_play)
            self._anim_bar.step_prev_clicked.connect(lambda: self.canvas.step_anim_frame(-1))
            self._anim_bar.step_next_clicked.connect(lambda: self.canvas.step_anim_frame(1))
            self._anim_bar.seek_requested.connect(self.canvas.seek_anim_frame)
            self._anim_bar.speed_changed.connect(self.canvas.set_anim_speed)
            self._attach_fade_widget(self._anim_bar)
        return self._anim_bar

    @property
    def video_bar(self) -> "VideoControlBar":
        if self._video_bar is None:
            from .video_bar import VideoControlBar

            self._video_bar = VideoControlBar(self)
            self._video_bar.hide()
            self._video_bar.live_toggled.connect(self.toggle_live_playback)
            self._video_bar.play_pause_clicked.connect(self.toggle_video_play)
            self._video_bar.step_seconds_requested.connect(self.step_video_seconds)
            self._video_bar.step_frames_requested.connect(self.step_video_frames)
            self._video_bar.scrub_pressed.connect(self._on_video_scrub_pressed)
            self._video_bar.scrub_moved.connect(self._on_video_scrub_moved)
            self._video_bar.scrub_finished.connect(self._on_video_scrub_finished)
            self._video_bar.scrubbing_changed.connect(self._on_video_scrubbing_changed)
            self._video_bar.hover_preview_requested.connect(self._on_video_hover_preview)
            self._video_bar.hover_preview_cleared.connect(self._on_video_hover_cleared)
            self._video_bar.rate_changed.connect(self.set_video_rate)
            self._video_bar.mute_toggled.connect(self.toggle_video_mute)
            self._video_bar.volume_changed.connect(self.set_video_volume)
            self._video_bar.capture_frame_requested.connect(self.capture_video_frame)
            self._video_bar.convert_requested.connect(self.export_current_image)
            self._video_bar.info_requested.connect(self.toggle_info_panel)
            self._video_bar.compare_requested.connect(self.toggle_compare)
            self._video_bar.filmstrip_requested.connect(self.toggle_filmstrip)
            self._video_bar.fullscreen_requested.connect(self.toggle_fullscreen)
            self._video_bar.settings_requested.connect(self.open_settings)
            self._video_bar.menu_visibility_changed.connect(self._on_video_menu_visibility_changed)
            self._video_bar.layout_changed.connect(self._layout_overlays)
            self._video_bar.set_volume(self._cfg.video_volume / 100.0, bool(self._cfg.video_muted))
            self._attach_fade_widget(self._video_bar)
        return self._video_bar

    @property
    def video_preview_popup(self) -> "VideoPreviewPopup":
        if self._video_preview_popup is None:
            from .video_bar import VideoPreviewPopup

            self._video_preview_popup = VideoPreviewPopup(self)
            self._video_preview_popup.hide()
        return self._video_preview_popup

    @property
    def crop_bar(self) -> "CropControlBar":
        if self._crop_bar is None:
            from .crop_bar import CropControlBar

            self._crop_bar = CropControlBar(show_grid=self._cfg.crop_grid, parent=self)
            self._crop_bar.hide()
            self._crop_bar.aspect_changed.connect(self.canvas.set_crop_aspect)
            self._crop_bar.swap_orientation_clicked.connect(self.canvas.flip_crop_aspect)
            self._crop_bar.dimensions_submitted.connect(self.canvas.set_crop_dimensions)
            self._crop_bar.trim_transparent_clicked.connect(self._trim_transparent_border)
            self._crop_bar.grid_toggled.connect(self._on_crop_grid_toggled)
            self._crop_bar.reset_clicked.connect(self.canvas.reset_crop_selection)
            self._crop_bar.cancel_clicked.connect(self._cancel_crop)
            self._crop_bar.apply_clicked.connect(self._apply_crop)
        return self._crop_bar

    def _is_gallery_visible(self) -> bool:
        return self._gallery is not None and self._gallery.isVisibleTo(self)

    def _is_info_visible(self) -> bool:
        return self._info_panel is not None and self._info_panel.isVisibleTo(self)

    def _is_filmstrip_visible(self) -> bool:
        return self._filmstrip is not None and self._filmstrip.isVisibleTo(self)

    def _is_ocr_visible(self) -> bool:
        return self._ocr_panel is not None and self._ocr_panel.isVisibleTo(self)

    def _is_anim_visible(self) -> bool:
        return self._anim_bar is not None and self._anim_bar.isVisibleTo(self)

    def _is_video_visible(self) -> bool:
        return self._video_bar is not None and self._video_bar.isVisibleTo(self)

    def _is_crop_visible(self) -> bool:
        return self._crop_bar is not None and self._crop_bar.isVisibleTo(self)

    # ------------------------------------------------------------------
    # Core Window & Essential Widgets Setup
    # ------------------------------------------------------------------
    def _setup_window(self) -> None:
        self.setWindowTitle("WhiteSee")
        self.setWindowIcon(get_app_icon(64))
        self._native_dwm_frameless = (
            sys.platform == "win32" and QApplication.platformName().lower() == "windows"
        )
        if self._native_dwm_frameless:
            flags = Qt.WindowType.Window
            if self._cfg.always_on_top:
                flags |= Qt.WindowType.WindowStaysOnTopHint
            self.setWindowFlags(flags)
            self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        else:
            flags = Qt.WindowType.FramelessWindowHint | Qt.WindowType.Window
            if self._cfg.always_on_top:
                flags |= Qt.WindowType.WindowStaysOnTopHint
            self.setWindowFlags(flags)
        self.setAcceptDrops(True)
        self.setMouseTracking(True)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.setMinimumSize(460, 340)
        screen = QGuiApplication.primaryScreen()
        if screen:
            geo = screen.availableGeometry()
            max_w = max(self.minimumWidth(), int(round(geo.width() * 0.90)))
            max_h = max(self.minimumHeight(), int(round(geo.height() * 0.90)))
            init_w = min(max_w, max(self.minimumWidth(), int(self._cfg.window_width)))
            init_h = min(max_h, max(self.minimumHeight(), int(self._cfg.window_height)))
            self.resize(init_w, init_h)
            self.move(
                geo.center().x() - self.width() // 2,
                geo.center().y() - self.height() // 2,
            )
        else:
            self.resize(self._cfg.window_width, self._cfg.window_height)

    def _setup_widgets(self) -> None:
        self.canvas = ImageCanvas(self)
        self.canvas.zoom_changed.connect(self._on_zoom_changed)
        self.canvas.mouse_activity.connect(self._on_mouse_activity)
        self.canvas.wheel_navigate.connect(self._navigate_delta)
        self.canvas.ocr_box_clicked.connect(self._on_ocr_box_clicked)
        self.canvas.anim_frame_changed.connect(self._on_anim_frame)
        self.canvas.anim_state_changed.connect(self._on_anim_state)
        self.canvas.context_menu_requested.connect(self._show_canvas_context_menu)
        self.canvas.image_double_clicked.connect(self._on_image_double_clicked)
        self.canvas.crop_rect_changed.connect(self._on_crop_rect_changed)
        self.canvas.image_edited.connect(self._on_image_edited)

        self.canvas.welcome.open_file_clicked.connect(self.open_file_dialog)
        self.canvas.welcome.open_folder_clicked.connect(self.open_folder_dialog)
        self.canvas.welcome.recent_clicked.connect(self.open_path)
        self.canvas.welcome.clear_recent_clicked.connect(self._clear_recent_files)
        self.canvas.welcome.associate_clicked.connect(self.open_association_dialog)

        self.titlebar = FloatingTitleBar(self)
        self.titlebar.drag_requested.connect(self._start_system_move)
        self.titlebar.double_click_maximize.connect(self.toggle_maximize)
        self.titlebar.minimize_clicked.connect(self.showMinimized)
        self.titlebar.maximize_clicked.connect(self.toggle_maximize)
        self.titlebar.close_clicked.connect(self.close)
        self.titlebar.always_on_top_toggled.connect(self.toggle_always_on_top)
        self.titlebar.pin_clicked.connect(self.pin_current_image)
        self.titlebar.open_file_clicked.connect(self.open_file_dialog)
        self.titlebar.strategy_selected.connect(self._set_strategy)
        self.titlebar.double_click_action_selected.connect(self._set_double_click_action)
        self.titlebar.opening_mode_selected.connect(self._set_opening_mode)
        self.titlebar.toolbar_mode_selected.connect(self._set_toolbar_auto_hide)

        self.toolbar = FloatingToolBar(self)
        self.toolbar.prev_clicked.connect(self.prev_image)
        self.toolbar.next_clicked.connect(self.next_image)
        self.toolbar.zoom_out_clicked.connect(lambda: self.canvas.zoom_by(1 / 1.25))
        self.toolbar.fit_or_actual_clicked.connect(self.canvas.toggle_fit_or_actual)
        self.toolbar.zoom_in_clicked.connect(lambda: self.canvas.zoom_by(1.25))
        self.toolbar.rotate_ccw_clicked.connect(self._rotate_ccw)
        self.toolbar.rotate_cw_clicked.connect(self._rotate_cw)
        self.toolbar.flip_h_clicked.connect(self._flip_h)
        self.toolbar.crop_clicked.connect(self.toggle_crop_mode)
        self.toolbar.undo_clicked.connect(self.undo_edit)
        self.toolbar.pin_clicked.connect(self.pin_current_image)
        self.toolbar.ocr_clicked.connect(self.trigger_ocr)
        self.toolbar.compare_clicked.connect(lambda: self.toggle_compare())
        self.toolbar.filmstrip_clicked.connect(self.toggle_filmstrip)
        self.toolbar.gallery_clicked.connect(self.toggle_gallery)
        self.toolbar.info_clicked.connect(self.toggle_info_panel)
        self.toolbar.slideshow_clicked.connect(self.toggle_slideshow)
        self.toolbar.export_clicked.connect(self.export_current_image)
        self.toolbar.copy_clicked.connect(self.copy_image_to_clipboard)
        self.toolbar.trash_clicked.connect(self.delete_current_image)
        self.toolbar.fullscreen_clicked.connect(self.toggle_fullscreen)
        self.toolbar.settings_clicked.connect(self.open_settings)

        self.btn_edge_prev = EdgeNavButton("prev", self)
        self.btn_edge_prev.clicked.connect(self.prev_image)
        self.btn_edge_next = EdgeNavButton("next", self)
        self.btn_edge_next.clicked.connect(self.next_image)

        self.toast = ToastHUD(self)

        self._fade_map: dict[QWidget, tuple[QGraphicsOpacityEffect, QPropertyAnimation]] = {}
        for w in (self.titlebar, self.toolbar, self.btn_edge_prev, self.btn_edge_next):
            self._attach_fade_widget(w)

    def _attach_fade_widget(self, w: QWidget) -> None:
        eff = QGraphicsOpacityEffect(w)
        w_vis = True if (w is self.titlebar and not self.canvas.has_image()) else bool(self._toolbar_visible)
        init_op = 1.0 if w_vis else 0.0
        eff.setOpacity(init_op)
        eff.setEnabled(init_op < 0.99)
        w.setGraphicsEffect(eff)
        w.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, not w_vis)
        anim = QPropertyAnimation(eff, b"opacity", self)
        anim.setDuration(165)
        anim.setEasingCurve(QEasingCurve.Type.OutCubic)
        anim.finished.connect(lambda e=eff: e.setEnabled(False) if e.opacity() >= 0.99 else None)
        self._fade_map[w] = (eff, anim)

    def _setup_timers_and_anims(self) -> None:
        self._idle_timer = QTimer(self)
        self._idle_timer.setSingleShot(True)
        self._idle_timer.timeout.connect(self._on_mouse_idle)

        self._cursor_hide_timer = QTimer(self)
        self._cursor_hide_timer.setSingleShot(True)
        self._cursor_hide_timer.timeout.connect(self._hide_cursor_in_fullscreen)

        self._slideshow_timer = QTimer(self)
        self._slideshow_timer.timeout.connect(self.next_image)

        self._seek_throttle_timer = QTimer(self)
        self._seek_throttle_timer.setSingleShot(True)
        self._seek_throttle_timer.timeout.connect(self._flush_throttled_seek)

        self._video_present_timer = QTimer(self)
        self._video_present_timer.setTimerType(Qt.TimerType.PreciseTimer)
        self._video_present_timer.setSingleShot(True)
        self._video_present_timer.timeout.connect(self._present_pending_video_frame)

    def _apply_config_to_ui(self, skip_recent: bool = False) -> None:
        self.canvas.set_strategy(self._cfg.window_strategy)
        self.canvas.set_wheel_action(self._cfg.wheel_action)
        self.canvas.set_pan_button(self._cfg.pan_button)
        self.canvas.set_smooth_zoom(self._cfg.smooth_zoom)
        self.canvas.set_canvas_background(self._cfg.canvas_bg_mode, self._cfg.custom_canvas_color)
        self.canvas.set_canvas_backdrop_alpha(self._cfg.background_opacity, self._cfg.enable_frosted_glass)
        self.canvas.set_checkerboard_style(
            self._cfg.show_checkerboard,
            self._cfg.checker_tone,
            self._cfg.checker_size,
        )
        self.canvas.set_crop_grid(self._cfg.crop_grid)
        self.titlebar.set_strategy(self._cfg.window_strategy)
        self.titlebar.set_double_click_action(self._cfg.double_click_action)
        self.titlebar.set_opening_mode(self._cfg.opening_mode)
        self.titlebar.set_toolbar_auto_hide(self._cfg.auto_hide_ui)
        self.titlebar.set_always_on_top(self._cfg.always_on_top)
        if self._gallery is not None:
            self._gallery.sync_controls(
                self._cfg.sort_mode, self._cfg.sort_descending, self._cfg.recursive_scan
            )
        if self._filmstrip is not None:
            self._filmstrip.set_thumb_size(self._cfg.filmstrip_thumb_size, commit=False)
            self._filmstrip.set_wheel_scroll_enabled(self._cfg.filmstrip_wheel_scroll)
        if self._compare_view is not None:
            self._compare_view.set_wheel_scroll_enabled(self._cfg.filmstrip_wheel_scroll)
        self._sync_filmstrip_state()
        self.toolbar.btn_info.set_active(self._info_panel_open)
        if not skip_recent:
            self._refresh_welcome_recent()

        if not self._cfg.auto_hide_ui:
            self._temp_bar_pinned = False
            self._idle_timer.stop()
            self._set_chrome_visible(True, instant=True)
        elif not self.canvas.has_image():
            self._set_chrome_visible(False, keep_titlebar=True, instant=True)
        self._sync_window_backdrop()
        if self.isVisible():
            self._sync_global_hotkey()
        self._backdrop_rev = -1
        self.update()

    def _sync_window_backdrop(self) -> None:
        if not self.isVisible():
            return
        want_acrylic = bool(
            self._cfg.enable_frosted_glass and not self._is_fullscreen and not self._active_video_path
        )
        apply_windows_dwm_style(
            int(self.winId()),
            rounded=not self._is_fullscreen,
            backdrop="acrylic" if want_acrylic else "none",
            hide_caption_buttons=self._native_dwm_frameless,
        )

    def _sync_filmstrip_state(self, repopulate: bool = False) -> None:
        media_active = (
            (self.canvas.has_image() or bool(self._pending_path or self._current_path))
            and not self.canvas.welcome.isVisibleTo(self)
        )
        want = (
            bool(self._cfg.show_filmstrip)
            and bool(self._image_list)
            and media_active
            and not self._is_gallery_visible()
            and not self._is_crop_visible()
            and not self.canvas.is_cropping()
        )
        self.toolbar.btn_filmstrip.set_active(want)
        if want:
            bar = self.filmstrip
            if repopulate or bar.list_widget.count() != len(self._image_list):
                bar.set_images(self._image_list, max(0, self._current_index))
            elif 0 <= self._current_index < len(self._image_list):
                bar.set_current_index(self._current_index)
            if not bar.isVisible():
                bar.show()
            self._layout_overlays()
            QTimer.singleShot(0, bar._request_visible_thumbs)
            QTimer.singleShot(45, bar._request_visible_thumbs)
        elif self._filmstrip is not None and self._filmstrip.isVisible():
            self._filmstrip.hide()
            self._layout_overlays()

    def _refresh_welcome_recent(self) -> None:
        self.canvas.welcome.set_recent_files(
            self._cfg_mgr.get_recent_files(),
            enabled=self._cfg.enable_recent_files,
        )

    def _clear_recent_files(self) -> None:
        self._cfg_mgr.clear_recent()
        self._refresh_welcome_recent()
        self.show_toast("已清空最近打开记录")

    def _toggle_recent_files_setting(self) -> None:
        self._cfg.enable_recent_files = not self._cfg.enable_recent_files
        if not self._cfg.enable_recent_files:
            self._cfg.recent_files = []
        self._cfg_mgr.save()
        self._refresh_welcome_recent()
        self.show_toast("已开启「最近打开」记录" if self._cfg.enable_recent_files else "已关闭「最近打开」记录")

    def showEvent(self, event) -> None:
        super().showEvent(event)
        self._sync_window_backdrop()
        self._sync_global_hotkey()
        self._layout_overlays()
        if self._filmstrip is not None and self._filmstrip.isVisible():
            QTimer.singleShot(0, self._filmstrip._request_visible_thumbs)
        if not self.canvas.welcome.isVisibleTo(self):
            QTimer.singleShot(0, self._focus_canvas)
        if not self._startup_update_scheduled:
            self._startup_update_scheduled = True
            from ..core.updater import cleanup_obsolete_cache, consume_pending_update_version, is_newer_version

            just_updated = False
            try:
                just_updated = ("--just-updated" in sys.argv) or consume_pending_update_version(__version__)
                cleanup_obsolete_cache(current_version=__version__)
            except Exception:
                pass

            last_seen = self._cfg.last_seen_version
            show_upgraded = False
            if last_seen != __version__:
                show_upgraded = bool(last_seen and is_newer_version(__version__, last_seen))
                self._cfg.last_seen_version = __version__
                self._cfg_mgr.save()
            if just_updated or (show_upgraded and not self._cfg.mute_update_prompts):
                self.raise_()
                self.activateWindow()
                if sys.platform == "win32":
                    try:
                        ctypes.windll.user32.SetForegroundWindow(int(self.winId()))
                    except Exception:
                        pass
                QTimer.singleShot(600, self, self.show_whats_new_dialog)
            if self._cfg.auto_check_updates and not self._cfg.mute_update_prompts:
                QTimer.singleShot(3500, self, lambda: self.check_for_updates(manual=False))

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setCompositionMode(QPainter.CompositionMode.CompositionMode_Source)
        if self.canvas.has_image():
            bg = self.canvas.get_canvas_background_color()
            if self._is_fullscreen:
                bg = QColor(bg.red(), bg.green(), bg.blue(), 255)
        elif self._cfg.enable_frosted_glass and not self._is_fullscreen:
            bg = QColor(8, 9, 12, 152)
        else:
            bg = QColor(12, 13, 17, 255)
        p.fillRect(self.rect(), bg)
        if not self._is_fullscreen and not self.isMaximized() and not is_windows_11():
            p.setCompositionMode(QPainter.CompositionMode.CompositionMode_SourceOver)
            p.setPen(QPen(QColor(255, 255, 255, 26), 1))
            p.drawRect(self.rect().adjusted(0, 0, -1, -1))

    def resizeEvent(self, event) -> None:
        super().resizeEvent(event)
        self._layout_overlays()

    def _is_pure_video_mode(self) -> bool:
        return bool(self._active_video_path) and not bool(self._live_video_path)

    def _is_portrait_video(self) -> bool:
        if not (self._active_video_path or (self._live_video_path and self._live_playing)):
            return False
        if self._active_video_meta is not None and self._active_video_meta.width > 0 and self._active_video_meta.height > 0:
            return self._active_video_meta.height > self._active_video_meta.width
        sz = self.canvas.image_size()
        return sz.width() > 0 and sz.height() > 0 and sz.height() > sz.width()

    def _is_video_actively_playing(self) -> bool:
        if self._media_player is None or not self._active_video_path:
            return False
        from PySide6.QtMultimedia import QMediaPlayer

        return self._media_player.playbackState() == QMediaPlayer.PlaybackState.PlayingState

    def _on_video_menu_visibility_changed(self, open_: bool) -> None:
        self._video_bar_menu_open = bool(open_)
        if open_:
            self._idle_timer.stop()
            if self._video_bar is not None:
                self._set_widget_fade(self._video_bar, True)
        elif (self._cfg.auto_hide_ui or self._cfg.auto_hide_video_controls) and self._is_video_actively_playing() and not self._temp_bar_pinned:
            self._idle_timer.start(1800)

    def _layout_overlays(self) -> None:
        w, h = self.width(), self.height()
        self.titlebar.set_compact_mode(w < 760 or self._is_portrait_video(), width=w)
        title_h = self.titlebar.height()
        film_h = (self._filmstrip.height() + 8) if (self._is_filmstrip_visible() and not self._is_gallery_visible()) else 0
        info_w = min(self._info_panel.preferred_width(), max(200, int(w * 0.36))) if self._is_info_visible() else 0
        canvas_w = max(120, w - info_w)
        canvas_h = max(120, h - film_h)

        self.canvas.setGeometry(0, 0, canvas_w, canvas_h)
        if self._gallery is not None:
            self._gallery.setGeometry(0, 0, w, h)
        if self._compare_view is not None:
            self._compare_view.setGeometry(0, title_h, w, max(160, h - title_h))
        self.titlebar.setGeometry(0, 0, w, title_h)

        if self._is_info_visible():
            self._info_panel.setGeometry(w - info_w, title_h, info_w, max(160, h - title_h - film_h))

        if self._is_filmstrip_visible() and not self._is_gallery_visible():
            fw = max(240, w - 16)
            self._filmstrip.setGeometry(8, h - self._filmstrip.height() - 8, fw, self._filmstrip.height())

        tb_w = min(self.toolbar.sizeHint().width(), canvas_w - 20)
        tb_h = self.toolbar.height()
        tb_y = h - tb_h - 12 - film_h
        self.toolbar.setGeometry((canvas_w - tb_w) // 2, max(54, tb_y), tb_w, tb_h)

        if self._is_anim_visible() and not self._is_gallery_visible():
            ab_w = self._anim_bar.sizeHint().width()
            ab_h = self._anim_bar.height()
            self._anim_bar.setGeometry((canvas_w - ab_w) // 2, max(52, tb_y - ab_h - 8), ab_w, ab_h)

        if self._is_video_visible() and not self._is_gallery_visible():
            from .video_bar import VideoControlBar

            self._video_bar.set_compact_mode(VideoControlBar.should_use_compact(canvas_w, self._is_portrait_video()))
            vb_w = self._video_bar.target_width(canvas_w)
            vb_h = self._video_bar.height()
            base_top = tb_y if self.toolbar.isVisible() else (h - film_h)
            gap = 8 if self.toolbar.isVisible() else 10
            self._video_bar.setGeometry((canvas_w - vb_w) // 2, max(title_h + 6, base_top - vb_h - gap), vb_w, vb_h)

        if self._is_crop_visible():
            cw = min(max(self._crop_bar.sizeHint().width(), 640), max(360, canvas_w - 24))
            ch = self._crop_bar.sizeHint().height()
            self._crop_bar.setGeometry((canvas_w - cw) // 2, max(54, canvas_h - ch - 14), cw, ch)

        nav_y = (canvas_h - self.btn_edge_prev.height()) // 2
        self.btn_edge_prev.move(14, nav_y)
        self.btn_edge_next.move(canvas_w - self.btn_edge_next.width() - 14, nav_y)

        if self._is_ocr_visible():
            ox = min(18, max(8, canvas_w - self._ocr_panel.width() - 12))
            self._ocr_panel.move(ox, 56)

        self.canvas.lower()
        if self._is_gallery_visible():
            self._gallery.raise_()
        if self._is_compare_visible():
            self._compare_view.raise_()
        if self._is_info_visible():
            self._info_panel.raise_()
        if self._is_filmstrip_visible():
            self._filmstrip.raise_()
        if self._is_ocr_visible():
            self._ocr_panel.raise_()
        self.btn_edge_prev.raise_()
        self.btn_edge_next.raise_()
        if self._anim_bar is not None:
            self._anim_bar.raise_()
        if self._video_bar is not None:
            self._video_bar.raise_()
        if self._video_preview_popup is not None and self._video_preview_popup.isVisible():
            self._video_preview_popup.raise_()
        self.toolbar.raise_()
        if self._is_crop_visible():
            self._crop_bar.raise_()
        self.titlebar.raise_()
        self.toast.raise_()

        self._update_nav_button_visibility()

    def _update_nav_button_visibility(self) -> None:
        if self._is_compare_visible():
            self.btn_edge_prev.setVisible(False)
            self.btn_edge_next.setVisible(False)
            self.toolbar.setVisible(False)
            return
        gal = self._is_gallery_visible()
        crop = self._is_crop_visible() or self.canvas.is_cropping()
        show_nav = len(self._image_list) > 1 and not gal and not crop and self.canvas.has_image()
        self.btn_edge_prev.setVisible(show_nav)
        self.btn_edge_next.setVisible(show_nav)
        self.toolbar.setVisible(not gal and not crop and self.canvas.has_image() and not self._is_pure_video_mode())

    # ------------------------------------------------------------------
    # PotPlayer-style Auto-Hide Toolbar vs Always-Visible Mode
    # ------------------------------------------------------------------
    def _set_toolbar_auto_hide(self, auto_hide: bool) -> None:
        self._cfg.auto_hide_ui = auto_hide
        self._temp_bar_pinned = False
        self._cfg_mgr.save()
        self.titlebar.set_toolbar_auto_hide(auto_hide)
        if auto_hide:
            # Enter PotPlayer auto-hide mode: hide until mouse moves on photo
            if self.canvas.has_image() and not self._is_gallery_visible():
                self._idle_timer.start(1200)
            self.show_toast("底部工具栏：自动隐藏（鼠标在照片移动时显示 · Tab 可临时固定）")
        else:
            self._idle_timer.stop()
            self._set_chrome_visible(True, instant=False)
            self.show_toast("底部工具栏：始终显示")

    def toggle_temp_bar_pin(self) -> None:
        if not self._cfg.auto_hide_ui:
            self.show_toast("当前为「始终显示」模式")
            return
        self._temp_bar_pinned = not self._temp_bar_pinned
        if self._temp_bar_pinned:
            self._idle_timer.stop()
            self._set_chrome_visible(True, instant=False)
            self.show_toast("已临时固定工具栏（再按 Tab 恢复自动隐藏）")
        else:
            if self.canvas.has_image() and not self._is_gallery_visible() and not self._is_crop_visible():
                self._idle_timer.start(900)
            self.show_toast("已恢复自动隐藏工具栏")

    def _on_mouse_activity(self, _pos: QPoint) -> None:
        """Triggered ONLY on genuine physical mouse cursor movement inside the App photo."""
        if self.cursor().shape() == Qt.CursorShape.BlankCursor or self.canvas.cursor().shape() == Qt.CursorShape.BlankCursor:
            self.unsetCursor()
            self.canvas.unsetCursor()

        if self._cfg.auto_hide_ui:
            if self.canvas.has_image() and not self._is_gallery_visible() and not self._is_crop_visible():
                self._set_chrome_visible(True)
                if not self._temp_bar_pinned:
                    delay = 1800 if self._is_video_actively_playing() else 1450
                    self._idle_timer.start(delay)
            else:
                self._idle_timer.stop()
        else:
            self._set_chrome_visible(True)
            if self._cfg.auto_hide_video_controls and self._is_video_visible() and self._is_video_actively_playing() and not self._temp_bar_pinned:
                self._idle_timer.start(1800)

        if self._is_fullscreen:
            self._cursor_hide_timer.start(2200)

    def _is_mouse_over_chrome(self) -> bool:
        if self._video_scrubbing or self._video_bar_menu_open or self._filmstrip_slider_dragging:
            return True
        gpos = self.mapFromGlobal(self.cursor().pos())
        candidates: list[QWidget | None] = [
            self.titlebar,
            self.toolbar,
            self._crop_bar,
            self._anim_bar,
            self._video_bar,
            self._filmstrip,
            self._info_panel,
            self._ocr_panel,
            self.btn_edge_prev,
            self.btn_edge_next,
        ]
        for w in candidates:
            if w is not None and w.isVisible() and w.geometry().contains(gpos):
                if w in self._fade_map:
                    eff = self._fade_map[w][0]
                    if eff.isEnabled() and eff.opacity() < 0.1:
                        continue
                return True
        return False

    def _on_mouse_idle(self) -> None:
        if (
            self._temp_bar_pinned
            or self._video_scrubbing
            or self._video_bar_menu_open
            or self._filmstrip_slider_dragging
            or self._is_compare_visible()
            or self._is_crop_visible()
            or not self.canvas.has_image()
            or self._is_gallery_visible()
        ):
            return
        if QApplication.activePopupWidget() is not None:
            self._idle_timer.start(800)
            return
        if self._is_mouse_over_chrome():
            self._idle_timer.start(700)
            return
        if self._cfg.auto_hide_ui:
            keep_video = self._is_video_visible() and self._is_pure_video_mode() and not self._is_video_actively_playing()
            self._set_chrome_visible(False)
            if keep_video and self._video_bar is not None:
                self._set_widget_fade(self._video_bar, True)
        elif self._cfg.auto_hide_video_controls and self._is_video_visible() and self._is_video_actively_playing():
            self._set_widget_fade(self._video_bar, False)

    def leaveEvent(self, event) -> None:
        """PotPlayer signature behavior: hide bottom toolbar immediately when cursor leaves window."""
        if self._video_preview_popup is not None and not self._video_scrubbing:
            self._video_preview_popup.hide()
        if (
            not self._temp_bar_pinned
            and not self._video_scrubbing
            and not self._video_bar_menu_open
            and not self._is_crop_visible()
            and self.canvas.has_image()
            and not self._is_gallery_visible()
            and QApplication.activePopupWidget() is None
        ):
            if self._cfg.auto_hide_ui:
                self._idle_timer.stop()
                keep_video = self._is_video_visible() and self._is_pure_video_mode() and not self._is_video_actively_playing()
                self._set_chrome_visible(False)
                if keep_video and self._video_bar is not None:
                    self._set_widget_fade(self._video_bar, True)
            elif self._cfg.auto_hide_video_controls and self._is_video_visible() and self._is_video_actively_playing():
                self._idle_timer.stop()
                self._set_widget_fade(self._video_bar, False)
        super().leaveEvent(event)

    def _hide_cursor_in_fullscreen(self) -> None:
        if self._is_fullscreen and not self._is_mouse_over_chrome() and not self._is_gallery_visible():
            self.canvas.setCursor(Qt.CursorShape.BlankCursor)

    def _set_widget_fade(self, w: QWidget, visible: bool, instant: bool = False) -> None:
        entry = self._fade_map.get(w)
        if entry is None:
            return
        eff, anim = entry
        target = 1.0 if visible else 0.0
        anim.stop()
        cur_op = eff.opacity() if eff.isEnabled() else 1.0
        if instant or abs(cur_op - target) < 0.02:
            eff.setOpacity(target)
            eff.setEnabled(target < 0.99)
        else:
            eff.setOpacity(cur_op)
            eff.setEnabled(True)
            anim.setDuration(140 if visible else 175)
            anim.setStartValue(cur_op)
            anim.setEndValue(target)
            anim.start()
        w.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, not visible)

    def _set_chrome_visible(
        self,
        visible: bool,
        keep_titlebar: bool = False,
        instant: bool = False,
    ) -> None:
        self._toolbar_visible = visible
        for w in list(self._fade_map.keys()):
            w_vis = True if (w is self.titlebar and keep_titlebar) else visible
            self._set_widget_fade(w, w_vis, instant=instant)

    # ------------------------------------------------------------------
    # Native frameless window move & edge resize (Windows 10/11 smooth)
    # ------------------------------------------------------------------
    def _edges_at(self, pos: QPoint) -> Qt.Edge:
        if self.isMaximized() or self._is_fullscreen:
            return Qt.Edge(0)
        m = self.RESIZE_MARGIN
        edges = Qt.Edge(0)
        if pos.x() <= m:
            edges |= Qt.Edge.LeftEdge
        elif pos.x() >= self.width() - m:
            edges |= Qt.Edge.RightEdge
        if pos.y() <= m:
            edges |= Qt.Edge.TopEdge
        elif pos.y() >= self.height() - m:
            edges |= Qt.Edge.BottomEdge
        return edges

    def _start_system_move(self) -> None:
        if self._is_fullscreen:
            return
        wh = self.windowHandle()
        if wh:
            wh.startSystemMove()

    def _sync_global_hotkey(self) -> None:
        if sys.platform != "win32":
            return
        hwnd = int(self.winId())
        if not hwnd:
            return
        if self._cfg.global_hotkey_enabled:
            if not self._hotkey_registered:
                try:
                    # MOD_CONTROL (0x0002) | MOD_ALT (0x0001) = 0x0003, VK_N = 0x4E
                    self._hotkey_registered = bool(
                        ctypes.windll.user32.RegisterHotKey(hwnd, self._hotkey_id, 0x0003, 0x4E)
                    )
                except Exception:
                    self._hotkey_registered = False
        else:
            self._unregister_global_hotkey()

    def _unregister_global_hotkey(self) -> None:
        if sys.platform != "win32" or not self._hotkey_registered:
            return
        try:
            hwnd = int(self.winId())
            if hwnd:
                ctypes.windll.user32.UnregisterHotKey(hwnd, self._hotkey_id)
        except Exception:
            pass
        self._hotkey_registered = False

    def focusNextPrevChild(self, next: bool) -> bool:
        if self.canvas.has_image() and not self._is_crop_visible() and not self._is_gallery_visible():
            return False
        return super().focusNextPrevChild(next)

    def nativeEvent(self, eventType, message):
        """Handle Win32 global hotkey (WM_HOTKEY), frameless client area (WM_NCCALCSIZE), and edge resize."""
        if sys.platform == "win32":
            try:
                msg = ctypes.wintypes.MSG.from_address(int(message))
                if msg.message == 0x0312 and int(msg.wParam) == self._hotkey_id:  # WM_HOTKEY
                    QTimer.singleShot(0, self.pin_from_clipboard_global)
                    return True, 0
                if msg.message == 0x0083 and getattr(self, "_native_dwm_frameless", False):  # WM_NCCALCSIZE
                    if msg.wParam != 0 and msg.lParam and ctypes.windll.user32.IsZoomed(msg.hWnd) and not self._is_fullscreen:
                        user32 = ctypes.windll.user32
                        user32.MonitorFromWindow.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
                        user32.MonitorFromWindow.restype = ctypes.c_void_p
                        user32.GetMonitorInfoW.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
                        user32.GetMonitorInfoW.restype = ctypes.c_int
                        hmon = user32.MonitorFromWindow(msg.hWnd, 2)
                        mi = _MONITORINFO()
                        mi.cbSize = ctypes.sizeof(_MONITORINFO)
                        if hmon and user32.GetMonitorInfoW(hmon, ctypes.byref(mi)):
                            rc = ctypes.wintypes.RECT.from_address(int(msg.lParam))
                            rc.left = mi.rcWork.left
                            rc.top = mi.rcWork.top
                            rc.right = mi.rcWork.right
                            rc.bottom = mi.rcWork.bottom
                    return True, 0
                if msg.message == 0x0084 and not self._is_fullscreen and not self.isMaximized():  # WM_NCHITTEST
                    x = ctypes.c_short(msg.lParam & 0xFFFF).value
                    y = ctypes.c_short((msg.lParam >> 16) & 0xFFFF).value
                    rect = ctypes.wintypes.RECT()
                    ctypes.windll.user32.GetWindowRect(msg.hWnd, ctypes.byref(rect))
                    dpr = self.devicePixelRatioF()
                    b = max(6, int(round(7 * dpr)))
                    top_b = max(4, int(round(5 * dpr)))
                    # Narrow bottom resize hit-strip when filmstrip slider is visible so dragging never resizes window.
                    bot_b = max(3, int(round(4 * dpr))) if (self._is_filmstrip_visible() or self._is_compare_visible()) else b

                    on_left = rect.left <= x < rect.left + b
                    on_right = rect.right - b <= x <= rect.right
                    on_top = rect.top <= y < rect.top + top_b
                    on_bottom = rect.bottom - bot_b <= y <= rect.bottom

                    if on_top and on_left:
                        return True, 13
                    if on_top and on_right:
                        return True, 14
                    if on_bottom and on_left:
                        return True, 16
                    if on_bottom and on_right:
                        return True, 17
                    if on_left:
                        return True, 10
                    if on_right:
                        return True, 11
                    if on_top:
                        return True, 12
                    if on_bottom:
                        return True, 15
            except Exception:
                pass
        return super().nativeEvent(eventType, message)

    def mousePressEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            edges = self._edges_at(event.position().toPoint())
            if edges and self.windowHandle():
                self.windowHandle().startSystemResize(edges)
                event.accept()
                return
        super().mousePressEvent(event)

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        pt = event.position().toPoint()
        edges = self._edges_at(pt)
        if edges in (Qt.Edge.LeftEdge | Qt.Edge.TopEdge, Qt.Edge.RightEdge | Qt.Edge.BottomEdge):
            self.setCursor(Qt.CursorShape.SizeFDiagCursor)
        elif edges in (Qt.Edge.RightEdge | Qt.Edge.TopEdge, Qt.Edge.LeftEdge | Qt.Edge.BottomEdge):
            self.setCursor(Qt.CursorShape.SizeBDiagCursor)
        elif edges in (Qt.Edge.LeftEdge, Qt.Edge.RightEdge):
            self.setCursor(Qt.CursorShape.SizeHorCursor)
        elif edges in (Qt.Edge.TopEdge, Qt.Edge.BottomEdge):
            self.setCursor(Qt.CursorShape.SizeVerCursor)
        else:
            self.unsetCursor()
        super().mouseMoveEvent(event)

    def _hide_floating_tooltips(self) -> None:
        if self._video_preview_popup is not None:
            self._video_preview_popup.hide()
        if hasattr(self, "toast") and self.toast is not None:
            self.toast.hide()

    def hideEvent(self, event) -> None:
        self._hide_floating_tooltips()
        super().hideEvent(event)

    def changeEvent(self, event) -> None:
        if event.type() == QEvent.Type.WindowStateChange and self.isMinimized():
            self._hide_floating_tooltips()
        super().changeEvent(event)

    # ------------------------------------------------------------------
    # Opening files, folders, clipboard, and drag & drop
    # ------------------------------------------------------------------
    def _focus_canvas(self) -> None:
        if self._is_gallery_visible():
            return
        if self.isVisible() and QApplication.activeWindow() is None:
            self.activateWindow()
        self.canvas.setFocus(Qt.FocusReason.OtherFocusReason)

    def _on_filmstrip_selected(self, index: int) -> None:
        self.goto_index(index, from_filmstrip=True)
        self._focus_canvas()

    def open_file_dialog(self) -> None:
        start_dir = self._current_folder or str(Path.home() / "Pictures")
        if not os.path.isdir(start_dir):
            start_dir = str(Path.home())
        path, _ = QFileDialog.getOpenFileName(self, "打开图片或视频", start_dir, build_file_dialog_filter())
        if path:
            self.open_path(path)
        elif not self.canvas.welcome.isVisibleTo(self):
            self._focus_canvas()

    def open_folder_dialog(self) -> None:
        start_dir = self._current_folder or str(Path.home() / "Pictures")
        if not os.path.isdir(start_dir):
            start_dir = str(Path.home())
        target = QFileDialog.getExistingDirectory(
            self,
            "选择图片或视频文件夹",
            start_dir,
            QFileDialog.Option.ShowDirsOnly,
        )
        if target:
            self.open_path(target)
        elif not self.canvas.welcome.isVisibleTo(self):
            self._focus_canvas()

    def _open_initial_fast(self, path: str) -> None:
        """Synchronously decode and stage initial CLI image BEFORE window.show() so Frame 1 shows the photo directly."""
        norm = os.path.normpath(os.path.abspath(path))
        if not os.path.exists(norm):
            self.canvas.welcome.show()
            self._set_chrome_visible(not self._cfg.auto_hide_ui, keep_titlebar=True, instant=True)
            self._refresh_welcome_recent()
            return

        if os.path.isdir(norm):
            self._stop_video()
            self._active_recursive = True
            if self._gallery is not None:
                self._gallery.sync_controls(self._cfg.sort_mode, self._cfg.sort_descending, True)
            first = find_first_media_in_folder(norm, recursive=True)
            if not first:
                self.canvas.welcome.show()
                self._set_chrome_visible(not self._cfg.auto_hide_ui, keep_titlebar=True, instant=True)
                self._refresh_welcome_recent()
                return
            self._current_folder = norm
            self._image_list = [first]
            self._current_index = 0
            self._current_path = first
            self._pending_path = first
            self._layout_overlays()
            loaded = load_image_sync(first)
            self._cache.put_cached(first, loaded)
            self._display_loaded(loaded, initial_open=True)
            self._cfg_mgr.add_recent(first)
            self._sync_filmstrip_state(repopulate=True)
            self._layout_overlays()
            QTimer.singleShot(
                0,
                lambda f=norm, t=first: self._start_async_folder_scan(f, True, target_path=t, notify_count=True),
            )
            return

        self._active_recursive = bool(self._cfg.recursive_scan)
        self._current_folder = os.path.dirname(norm)
        self._image_list = [norm]
        self._current_index = 0
        self._current_path = norm
        self._pending_path = norm
        self._layout_overlays()

        loaded = load_image_sync(norm)
        self._cache.put_cached(norm, loaded)
        self._display_loaded(loaded, initial_open=True)
        self._sync_filmstrip_state(repopulate=True)
        self._layout_overlays()
        QTimer.singleShot(
            0,
            lambda f=self._current_folder, r=self._active_recursive, t=norm: self._start_async_folder_scan(
                f, r, target_path=t, notify_count=False
            ),
        )

    def _populate_folder_views_after_show(self, idx: int) -> None:
        self._sync_filmstrip_state(repopulate=True)
        if self._gallery is not None and 0 <= idx < len(self._image_list):
            self._gallery.set_images(self._image_list, self._image_list[idx])
        self._layout_overlays()
        self._preload_neighbors(idx)

    def _start_async_folder_scan(
        self,
        folder: str,
        recursive: bool,
        target_path: str | None = None,
        notify_count: bool = False,
    ) -> None:
        self._scan_gen += 1
        gen = self._scan_gen
        self._scan_target_path = os.path.normpath(target_path) if target_path else None
        self._scan_notify_count = notify_count
        if self._scan_worker is not None and self._scan_worker.isRunning():
            self._retired_scan_workers.append(self._scan_worker)
        worker = _FolderScanWorker(
            gen=gen,
            folder=folder,
            recursive=recursive,
            sort_mode=self._cfg.sort_mode,
            descending=self._cfg.sort_descending,
            parent=self,
        )
        worker.finished_scan.connect(self._on_async_folder_scan_done)
        worker.finished.connect(lambda w=worker: self._cleanup_scan_worker(w))
        self._scan_worker = worker
        worker.start()

    def _cleanup_scan_worker(self, worker: _FolderScanWorker) -> None:
        if worker in self._retired_scan_workers:
            self._retired_scan_workers.remove(worker)
        if worker is self._scan_worker and not worker.isRunning():
            self._scan_worker = None
        worker.deleteLater()

    def _on_async_folder_scan_done(self, gen: int, folder: str, scanned: list[str]) -> None:
        if gen != self._scan_gen:
            return
        if os.path.normcase(os.path.normpath(folder)) != os.path.normcase(os.path.normpath(self._current_folder)):
            return
        cur = os.path.normpath(self._current_path) if self._current_path else self._scan_target_path
        if cur:
            norm_map = {os.path.normcase(os.path.normpath(p)): p for p in scanned}
            cur_match = norm_map.get(os.path.normcase(cur))
            if cur_match is None and os.path.exists(cur):
                scanned.insert(0, cur)
                cur_match = cur
            self._image_list = scanned
            if cur_match and cur_match in self._image_list:
                self._current_index = self._image_list.index(cur_match)
                self._current_path = cur_match
                self._pending_path = cur_match
            else:
                self._current_index = 0 if self._image_list else -1
        else:
            self._image_list = scanned
            self._current_index = 0 if self._image_list else -1

        self._populate_folder_views_after_show(max(0, self._current_index))
        if self._current_loaded and not self._current_loaded.qimage.isNull() and 0 <= self._current_index < len(self._image_list):
            p = self._image_list[self._current_index]
            meta_str = f"{self._current_loaded.original_width} × {self._current_loaded.original_height} · {self._current_loaded.format_label}"
            if self._current_loaded.is_animated:
                meta_str += f" · {self._current_loaded.frame_count} 帧"
            elif self._live_video_path:
                meta_str += " · LIVE 实况"
            self.titlebar.update_info(os.path.basename(p), self._current_index, len(self._image_list), meta_str)
        self._update_nav_button_visibility()
        self._preload_neighbors(max(0, self._current_index))
        if self._scan_notify_count and len(self._image_list) > 1:
            self.show_toast(f"已索引共 {len(self._image_list)} 个媒体文件（含子文件夹）", 1600)

    def _preload_neighbors(self, index: int) -> None:
        if not self._image_list:
            return
        neighbors: list[str] = []
        n = len(self._image_list)
        for offset in (1, 2, -1):
            ni = index + offset
            if self._cfg.loop_navigation:
                ni %= n
            if 0 <= ni < n and ni != index:
                cand = self._image_list[ni]
                if not is_video_file(cand):
                    neighbors.append(cand)
        if neighbors:
            self._cache.preload(neighbors)

    def open_path(self, path: str, _routed: bool = False) -> None:
        norm = os.path.normpath(path)
        if not os.path.exists(norm):
            self.show_toast("路径不存在")
            return
        if not _routed and self._open_router is not None and self._current_folder:
            self._open_router(norm, source_win=self)
            return
        if self.canvas.is_cropping() or self._is_crop_visible():
            self._cancel_crop(relayout=False)

        if os.path.isdir(norm):
            self._stop_video()
            self._active_recursive = True
            if self._gallery is not None:
                self._gallery.sync_controls(self._cfg.sort_mode, self._cfg.sort_descending, True)
            first = find_first_media_in_folder(norm, recursive=True)
            if not first:
                self.show_toast("该文件夹及子文件夹中没有找到支持的图片或视频")
                return
            self.canvas.welcome.hide()
            if self._is_gallery_visible():
                self.toggle_gallery(False)
            self._current_folder = norm
            self._image_list = [first]
            self._current_index = 0
            self._current_path = first
            self._pending_path = first
            cached = self._cache.get_cached(first)
            if cached is None and is_video_file(first):
                self.canvas.set_loading(True)
                self.titlebar.update_info(os.path.basename(first), 0, 1, "加载中…")
                cached = self._cache.request_image(first)
            if cached is not None:
                self._display_loaded(cached, initial_open=True)
            elif not is_video_file(first):
                cached = load_image_sync(first)
                self._cache.put_cached(first, cached)
                self._display_loaded(cached, initial_open=True)
            self._cfg_mgr.add_recent(first)
            self._sync_filmstrip_state(repopulate=True)
            self._layout_overlays()
            self._focus_canvas()
            QTimer.singleShot(0, self._focus_canvas)
            self._start_async_folder_scan(norm, True, target_path=first, notify_count=True)
            return

        self.canvas.welcome.hide()
        if self._is_gallery_visible():
            self.toggle_gallery(False)
        self._active_recursive = bool(self._cfg.recursive_scan)
        folder = os.path.dirname(norm)
        self._current_folder = folder
        self._current_path = norm
        self._pending_path = norm
        if not self._active_recursive:
            self._scan_gen += 1
            scanned = scan_folder(
                folder,
                recursive=False,
                sort_mode=self._cfg.sort_mode,
                descending=self._cfg.sort_descending,
            )
            norm_map = {os.path.normcase(os.path.normpath(p)): p for p in scanned}
            match = norm_map.get(os.path.normcase(norm))
            if match is None:
                scanned.insert(0, norm)
                match = norm
            self._image_list = scanned
            idx = self._image_list.index(match)
            self._current_index = idx
            self._current_path = match
            self._pending_path = match
        else:
            self._image_list = [norm]
            idx = 0
            self._current_index = 0

        cached = self._cache.get_cached(self._current_path)
        is_vid = is_video_file(self._current_path)
        if cached is None and is_vid:
            self._stop_video()
            self.canvas.set_loading(True)
            self.titlebar.update_info(os.path.basename(self._current_path), self._current_index, len(self._image_list), "加载中…")
            cached = self._cache.request_image(self._current_path)
        if cached is not None:
            self._display_loaded(cached, initial_open=True)
        elif not is_vid:
            cached = load_image_sync(self._current_path)
            self._cache.put_cached(self._current_path, cached)
            self._display_loaded(cached, initial_open=True)
        self._cfg_mgr.add_recent(self._current_path)
        self._sync_filmstrip_state(repopulate=True)
        if self._gallery is not None:
            self._gallery.set_images(self._image_list, self._current_path)
        if cached and not cached.qimage.isNull():
            meta_str = f"{cached.original_width} × {cached.original_height} · {cached.format_label}"
            if cached.is_animated:
                meta_str += f" · {cached.frame_count} 帧"
            self.titlebar.update_info(os.path.basename(self._current_path), self._current_index, len(self._image_list), meta_str)
        self._layout_overlays()
        self._focus_canvas()
        QTimer.singleShot(0, self._focus_canvas)
        if self._active_recursive:
            self._start_async_folder_scan(folder, True, target_path=self._current_path, notify_count=False)
        else:
            self._preload_neighbors(self._current_index)

    def paste_from_clipboard(self) -> None:
        if self.canvas.is_cropping() or self._is_crop_visible():
            self._cancel_crop(relayout=False)
        cb = QGuiApplication.clipboard()
        mime = cb.mimeData()
        if mime and mime.hasUrls():
            for url in mime.urls():
                local = url.toLocalFile()
                if local and (os.path.isdir(local) or is_supported_image(local)):
                    self.open_path(local)
                    return

        qimg = cb.image()
        if not qimg.isNull():
            self._stop_video()
            self._scan_gen += 1
            self._current_folder = ""
            self._image_list = []
            self._current_index = -1
            self._current_path = None
            self._pending_path = None
            self._current_loaded = LoadedImage(
                path="",
                qimage=qimg,
                original_width=qimg.width(),
                original_height=qimg.height(),
                format_label="CLIPBOARD",
                has_alpha=qimg.hasAlphaChannel(),
            )
            if self._is_gallery_visible():
                self.toggle_gallery(False)
            self.canvas.set_image(qimg, None, is_animated=False, apply_strategy=True)
            self.toolbar.btn_undo.setEnabled(self.canvas.can_undo())
            if self._anim_bar is not None:
                self._anim_bar.hide()
            self.titlebar.update_info(
                "剪贴板图片", -1, 0, f"{qimg.width()} × {qimg.height()} · CLIPBOARD"
            )
            self._refresh_info_panel()
            self._adapt_window_if_needed(qimg.width(), qimg.height())
            if not self._cfg.auto_hide_ui:
                self._set_chrome_visible(True, instant=True)
            self._sync_filmstrip_state()
            self._layout_overlays()
            self._focus_canvas()
            QTimer.singleShot(0, self._focus_canvas)
            self._schedule_auto_ocr()
            self.show_toast("已打开剪贴板图片（文字自动识别 · 按 P 贴图到桌面）")
        else:
            self.show_toast("剪贴板中没有图片")

    def dragEnterEvent(self, event: QDragEnterEvent) -> None:
        if event.mimeData().hasUrls():
            event.acceptProposedAction()

    def dropEvent(self, event: QDropEvent) -> None:
        urls = event.mimeData().urls()
        for url in urls:
            local = url.toLocalFile()
            if local and (os.path.isdir(local) or is_supported_image(local)):
                self.open_path(local)
                event.acceptProposedAction()
                return

    # ------------------------------------------------------------------
    # Navigation & Async Image Loading
    # ------------------------------------------------------------------
    def goto_index(self, index: int, from_filmstrip: bool = False) -> None:
        if not self._image_list:
            return
        if self.canvas.is_cropping() or self._is_crop_visible():
            self._cancel_crop(relayout=False)
        if self._cfg.loop_navigation:
            index = index % len(self._image_list)
        else:
            if index < 0:
                self.show_toast("已经是第一张")
                return
            if index >= len(self._image_list):
                self.show_toast("已经是最后一张")
                return

        self._stop_video()
        self._current_index = index
        path = self._image_list[index]
        self._current_path = path
        self._pending_path = path
        if self._filmstrip is not None:
            self._filmstrip.set_current_index(index, scroll=not from_filmstrip)
        if self._ocr_panel is not None:
            self._ocr_panel.hide()
        self._cancel_auto_ocr()
        self.canvas.clear_ocr_boxes()

        cached = self._cache.request_image(path)
        if cached is not None:
            self._display_loaded(cached)
        else:
            self.canvas.set_loading(True)
            self.titlebar.update_info(os.path.basename(path), index, len(self._image_list), "加载中…")

        self._preload_neighbors(index)

    def _on_image_decoded(self, path: str, loaded: LoadedImage) -> None:
        if self._pending_path and os.path.normpath(path) == os.path.normpath(self._pending_path):
            self._display_loaded(loaded)

    def _display_loaded(self, loaded: LoadedImage, initial_open: bool = False) -> None:
        self._stop_video()
        self._current_loaded = loaded
        name = os.path.basename(loaded.path) if loaded.path else "WhiteSee"
        if loaded.error or loaded.qimage.isNull():
            self.canvas.set_error(loaded.error or "无法显示此图片")
            if self._anim_bar is not None:
                self._anim_bar.hide()
            if self._video_bar is not None:
                self._video_bar.hide()
            self.titlebar.update_info(name, self._current_index, len(self._image_list), "解码失败")
            return

        is_vid = bool(loaded.path and is_video_file(loaded.path))
        self.setWindowTitle(f"{name} - WhiteSee")
        self.canvas.set_image(
            loaded.qimage,
            path=loaded.path,
            is_animated=loaded.is_animated,
            apply_strategy=True,
            build_mipmaps=not is_vid,
        )
        self.toolbar.btn_undo.setEnabled(self.canvas.can_undo())
        if self.canvas.is_animated():
            bar = self.anim_bar
            bar.setVisible(not self._is_gallery_visible())
            bar.set_playing(True)
            bar.update_frame(0, loaded.frame_count)
        elif self._anim_bar is not None:
            self._anim_bar.hide()

        is_vid = bool(loaded.path and is_video_file(loaded.path))
        live_vid = None
        if not is_vid and loaded.path and not loaded.is_animated:
            from ..core.media_engine import find_live_photo_video

            live_vid = find_live_photo_video(loaded.path)

        meta_str = f"{loaded.original_width} × {loaded.original_height} · {loaded.format_label}"
        if loaded.is_animated:
            meta_str += f" · {loaded.frame_count} 帧"
        elif live_vid:
            meta_str += " · LIVE 实况"

        self.titlebar.update_info(name, self._current_index, len(self._image_list), meta_str)

        if is_vid and loaded.path:
            self._cancel_auto_ocr()
            self._start_video(loaded.path, is_live=False, autoplay=True)
        elif live_vid:
            self._prepare_live_photo(live_vid)
            self._schedule_auto_ocr()
        else:
            self._schedule_auto_ocr()

        self._adapt_window_if_needed(loaded.original_width, loaded.original_height)
        self._refresh_info_panel()

        # PotPlayer-style auto-hide: start clean & hidden on initial photo open; only show when mouse moves on photo!
        if self._cfg.auto_hide_ui:
            if initial_open:
                self._idle_timer.stop()
                self._set_chrome_visible(False, instant=True)
        else:
            self._set_chrome_visible(True, instant=True)

        self._sync_filmstrip_state()
        self._layout_overlays()

    def _adapt_window_if_needed(self, img_w: int, img_h: int) -> None:
        if self._compare_active or self._cfg.window_strategy != WindowStrategy.ADAPT_WINDOW:
            return
        if self._is_fullscreen or self.isMaximized() or self._is_gallery_visible():
            return
        if img_w <= 0 or img_h <= 0:
            return

        screen = self.screen() or QGuiApplication.primaryScreen()
        if not screen:
            return
        avail = screen.availableGeometry()
        max_w = int(avail.width() * 0.86)
        max_h = int(avail.height() * 0.86)
        info_w = self._info_panel.width() if self._is_info_visible() else 0

        pad_w = 32 + info_w
        pad_h = 32
        target_w = img_w + pad_w
        target_h = img_h + pad_h

        if target_w > max_w or target_h > max_h:
            scale = min((max_w - pad_w) / img_w, (max_h - pad_h) / img_h)
            target_w = int(img_w * scale) + pad_w
            target_h = int(img_h * scale) + pad_h

        target_w = max(self.minimumWidth(), min(max_w, target_w))
        target_h = max(self.minimumHeight(), min(max_h, target_h))

        center = self.geometry().center()
        new_rect = QRect(0, 0, target_w, target_h)
        new_rect.moveCenter(center)
        if new_rect.left() < avail.left():
            new_rect.moveLeft(avail.left() + 8)
        if new_rect.top() < avail.top():
            new_rect.moveTop(avail.top() + 8)
        if new_rect.right() > avail.right():
            new_rect.moveRight(avail.right() - 8)
        if new_rect.bottom() > avail.bottom():
            new_rect.moveBottom(avail.bottom() - 8)
        self.setGeometry(new_rect)
        self._layout_overlays()
        self.canvas.fit_to_window()

    def prev_image(self) -> None:
        self._navigate_delta(-1)

    def next_image(self) -> None:
        self._navigate_delta(1)

    def _navigate_delta(self, delta: int) -> None:
        if not self._image_list:
            return
        self.goto_index(self._current_index + delta)

    # ------------------------------------------------------------------
    # Image Transforms, Pin to Desktop, OCR, Info, Gallery, Filmstrip
    # ------------------------------------------------------------------
    def _on_zoom_changed(self, zoom: float) -> None:
        has_img = self.canvas.has_image()
        self.titlebar.update_zoom(zoom, visible=has_img)

    def _rotate_cw(self) -> None:
        self.canvas.rotate_cw()
        self.show_toast("向右旋转 90°", 800)

    def _rotate_ccw(self) -> None:
        self.canvas.rotate_ccw()
        self.show_toast("向左旋转 90°", 800)

    def _flip_h(self) -> None:
        self.canvas.flip_horizontal()
        self.show_toast("水平镜像", 800)

    def _flip_v(self) -> None:
        self.canvas.flip_vertical()
        self.show_toast("垂直镜像", 800)

    def _on_image_edited(self) -> None:
        self.toolbar.btn_undo.setEnabled(self.canvas.can_undo())
        sz = self.canvas.image_size()
        if not sz.isEmpty():
            name = os.path.basename(self._current_path) if self._current_path else "剪贴板图片"
            fmt = self._current_loaded.format_label if self._current_loaded else ""
            meta_str = f"{sz.width()} × {sz.height()}" + (f" · {fmt}" if fmt else "") + " · 已编辑"
            idx = self._current_index if self._current_path else -1
            total = len(self._image_list) if self._current_path else 0
            self.titlebar.update_info(name, idx, total, meta_str)
        self._refresh_info_panel()
        self._schedule_auto_ocr()

    def toggle_crop_mode(self) -> None:
        if self._is_crop_visible() or self.canvas.is_cropping():
            self._cancel_crop()
        else:
            self._start_crop()

    def _start_crop(self) -> None:
        if not self.canvas.has_image() or self._is_gallery_visible():
            self.show_toast("请先打开一张图片")
            return
        if not self.canvas.start_crop():
            return
        if self._filmstrip is not None:
            self._filmstrip.hide()
        if self._anim_bar is not None:
            self._anim_bar.hide()
        if self._video_bar is not None:
            self._video_bar.hide()
        bar = self.crop_bar
        bar.chk_grid.blockSignals(True)
        bar.chk_grid.setChecked(self._cfg.crop_grid)
        bar.chk_grid.blockSignals(False)
        bar.reset_aspect_to_free()
        sz = self.canvas.image_size()
        bar.update_crop_readout(sz.width(), sz.height())
        bar.set_notice("拖边角调整 · 框内拖动 · Alt+拖动重画 · 方向键微调 (Shift 10px) · Enter 应用")
        bar.show()
        self.toolbar.btn_crop.set_active(True)
        self._idle_timer.stop()
        self._set_chrome_visible(True, keep_titlebar=True, instant=True)
        self._layout_overlays()

    def _cancel_crop(self, relayout: bool = True) -> None:
        self.canvas.cancel_crop()
        if self._crop_bar is not None:
            self._crop_bar.hide()
        self.toolbar.btn_crop.set_active(False)
        self._sync_filmstrip_state()
        if self.canvas.is_animated() and not self._is_gallery_visible():
            self.anim_bar.show()
        if (self._active_video_path or self._live_video_path) and not self._is_gallery_visible():
            self.video_bar.show()
        if relayout:
            if self._cfg.auto_hide_ui and not self._temp_bar_pinned and self.canvas.has_image():
                self._idle_timer.start(1000)
            self._layout_overlays()

    def _apply_crop(self) -> None:
        ok = self.canvas.commit_crop()
        if self._crop_bar is not None:
            self._crop_bar.hide()
        self.toolbar.btn_crop.set_active(False)
        self._sync_filmstrip_state()
        if self.canvas.is_animated() and not self._is_gallery_visible():
            self.anim_bar.show()
        self._layout_overlays()
        if ok:
            sz = self.canvas.image_size()
            self.show_toast(f"已应用裁剪：{sz.width()} × {sz.height()} px（Ctrl+Z 可撤销 · Ctrl+S 导出）", 1800)

    def _on_crop_rect_changed(self, w: int, h: int) -> None:
        if self._crop_bar is not None:
            self._crop_bar.update_crop_readout(w, h)

    def _on_crop_grid_toggled(self, show: bool) -> None:
        self._cfg.crop_grid = show
        self._cfg_mgr.save()
        self.canvas.set_crop_grid(show)

    def _trim_transparent_border(self, padding: int) -> None:
        notice = self.canvas.trim_transparent(padding)
        if self._crop_bar is not None:
            self._crop_bar.reset_aspect_to_free()
            self._crop_bar.set_notice(notice, highlight=True)

    def undo_edit(self) -> None:
        if not self.canvas.can_undo():
            self.show_toast("没有可撤销的编辑")
            return
        was_cropping = self._is_crop_visible() or self.canvas.is_cropping()
        if self.canvas.undo_edit():
            if was_cropping:
                if self._crop_bar is not None:
                    self._crop_bar.hide()
                self.toolbar.btn_crop.set_active(False)
                self._sync_filmstrip_state()
                if self.canvas.is_animated() and not self._is_gallery_visible():
                    self.anim_bar.show()
                self._layout_overlays()
            self.show_toast("已撤销上一步编辑")

    def export_current_image(self) -> None:
        qimg = self._get_current_video_qimage()
        if qimg.isNull() and not self._current_path:
            self.show_toast("当前没有可导出的图片或视频")
            return
        from .export_dialog import MediaConvertDialog

        dlg = MediaConvertDialog(
            src_path=self._current_path,
            current_frame=qimg if not qimg.isNull() else None,
            live_video_path=self._live_video_path,
            default_dir=self._current_folder,
            parent=self,
        )
        dlg.exec()

    def open_batch_convert_dialog(self) -> None:
        paths = self._image_list or ([self._current_path] if self._current_path else [])
        if not paths:
            self.show_toast("当前没有可批量转换的图片")
            return
        from .export_dialog import BatchConvertDialog

        dlg = BatchConvertDialog(paths, self._current_folder, self)
        dlg.exec()

    def new_sticky_note(self, text: str = "") -> None:
        from .pin_window import PinNoteWindow

        note = PinNoteWindow(text=text)
        note.closed.connect(self._on_note_closed)
        offset = (len(self._note_windows) % 6) * 24
        screen = QGuiApplication.primaryScreen()
        center = (
            self.geometry().center()
            if self.isVisible()
            else (screen.availableGeometry().center() if screen else QPoint(640, 400))
        )
        note.move(center.x() - note.width() // 2 + offset, center.y() - note.height() // 2 + offset)
        note.show()
        note.raise_()
        note.activateWindow()
        self._note_windows.append(note)

    def _on_note_closed(self, note: "PinNoteWindow") -> None:
        if note in self._note_windows:
            self._note_windows.remove(note)

    def pin_from_clipboard_global(self) -> None:
        cb = QGuiApplication.clipboard()
        qimg = cb.image()
        if not qimg.isNull():
            from .pin_window import PinImageWindow

            pin = PinImageWindow(qimg, title="剪贴板贴图")
            pin.closed.connect(self._on_pin_closed)
            screen = QGuiApplication.primaryScreen()
            avail = screen.availableGeometry() if screen else QRect(0, 0, 1280, 800)
            offset = (len(self._pin_windows) % 6) * 24
            cx = avail.center().x() - pin.width() // 2 + offset
            cy = avail.center().y() - pin.height() // 2 + offset
            pin.move(max(avail.left(), cx), max(avail.top(), cy))
            pin.show()
            pin.raise_()
            self._pin_windows.append(pin)
            return
        txt = cb.text()
        self.new_sticky_note(txt if txt else "")

    def pin_current_image(self) -> None:
        qimg = self._get_current_video_qimage()
        if qimg.isNull():
            self.show_toast("当前没有可贴图的图片")
            return
        from .pin_window import PinImageWindow

        title = os.path.basename(self._current_path) if self._current_path else "剪贴板贴图"
        pin = PinImageWindow(qimg, title=title)
        pin.closed.connect(self._on_pin_closed)
        offset = (len(self._pin_windows) % 6) * 26
        center = self.geometry().center()
        pin.move(center.x() - pin.width() // 2 + offset, center.y() - pin.height() // 2 + offset)
        pin.show()
        self._pin_windows.append(pin)
        self.show_toast("已钉图到桌面（滚轮缩放 · Ctrl+滚轮调透明度 · 双击关闭）", 2200)

    def _on_pin_closed(self, pin: "PinImageWindow") -> None:
        if pin in self._pin_windows:
            self._pin_windows.remove(pin)

    def _ensure_ocr_runner(self) -> "AsyncOcrRunner":
        if self._ocr_runner is None:
            from ..core.ocr_engine import AsyncOcrRunner

            self._ocr_runner = AsyncOcrRunner(self)
            self._ocr_runner.completed.connect(self._on_ocr_completed)
        return self._ocr_runner

    def _cancel_auto_ocr(self) -> None:
        self._auto_ocr_timer.stop()
        self._ocr_gen += 1
        self._last_ocr_gen = -1
        self._last_ocr_result = None
        self._ocr_panel_requested = False

    def _schedule_auto_ocr(self) -> None:
        self._cancel_auto_ocr()
        if not getattr(self._cfg, "auto_ocr_enabled", True):
            return
        if self._active_video_path or self.canvas.is_cropping() or not self.canvas.has_image():
            return
        self._auto_ocr_timer.start()

    def _run_auto_ocr(self) -> None:
        if not getattr(self._cfg, "auto_ocr_enabled", True):
            return
        if self._active_video_path or self.canvas.is_cropping() or not self.canvas.has_image():
            return
        qimg = self.canvas.get_current_transformed_qimage()
        if qimg.isNull():
            return
        self._ocr_gen += 1
        gen = self._ocr_gen
        self._ocr_panel_requested = False
        self._ensure_ocr_runner().start(qimg, self._cfg.ocr_language, generation=gen)

    def trigger_ocr(self) -> None:
        qimg = self._get_current_video_qimage()
        if qimg.isNull():
            self.show_toast("请先打开一张图片")
            return
        panel = self.ocr_panel
        panel.show()
        self.toolbar.btn_ocr.set_active(True)
        self._layout_overlays()
        if self._last_ocr_gen == self._ocr_gen and self._last_ocr_result is not None and not self._active_video_path:
            panel.set_result(self._last_ocr_result)
            if self._last_ocr_result.lines and panel.chk_boxes.isChecked():
                self.canvas.set_ocr_boxes(self._last_ocr_result.lines, visible=True)
            return
        self._ocr_gen += 1
        gen = self._ocr_gen
        self._ocr_panel_requested = True
        panel.set_busy()
        self._ensure_ocr_runner().start(qimg, self._cfg.ocr_language, generation=gen)

    def _run_ocr_with_lang(self, lang_tag: str) -> None:
        self._cfg.ocr_language = lang_tag
        self._cfg_mgr.save()
        qimg = self._get_current_video_qimage()
        if qimg.isNull():
            return
        self._ocr_gen += 1
        gen = self._ocr_gen
        self._ocr_panel_requested = True
        self.ocr_panel.set_busy()
        self._ensure_ocr_runner().start(qimg, lang_tag, generation=gen)

    def _on_ocr_completed(self, gen: int, result: "OcrResult") -> None:
        if gen != self._ocr_gen:
            return
        self._last_ocr_gen = gen
        self._last_ocr_result = result
        show_boxes = bool(self._is_ocr_visible() and self.ocr_panel.chk_boxes.isChecked())
        if result.lines:
            self.canvas.set_ocr_boxes(result.lines, visible=show_boxes)
        else:
            self.canvas.clear_ocr_boxes()
        if self._ocr_panel_requested or self._is_ocr_visible():
            self.ocr_panel.set_result(result)
            self._ocr_panel_requested = False

    def _toggle_ocr_boxes(self, checked: bool) -> None:
        self.canvas._show_ocr_boxes = checked
        self.canvas.update()

    def _on_ocr_box_clicked(self, text: str) -> None:
        QGuiApplication.clipboard().setText(text)
        preview = text if len(text) <= 24 else text[:22] + "…"
        self.show_toast(f"已复制：{preview}")

    def _on_ocr_closed(self) -> None:
        self.toolbar.btn_ocr.set_active(False)
        self.canvas._show_ocr_boxes = False
        self.canvas.update()

    def toggle_filmstrip(self, force: bool | None = None) -> None:
        target = (not self._cfg.show_filmstrip) if force is None else bool(force)
        self._cfg.show_filmstrip = target
        self._cfg_mgr.save()
        self._sync_filmstrip_state(repopulate=target)
        self._layout_overlays()

    def toggle_gallery(self, force: bool | None = None) -> None:
        cur_vis = self._is_gallery_visible()
        if not self._image_list and (force is None or force):
            if force is False:
                return
            self.show_toast("请先打开图片或文件夹")
            return
        target = (not cur_vis) if force is None else force
        if not target and self._gallery is None:
            return
        gal = self.gallery
        gal.setVisible(target)
        self.toolbar.btn_gallery.set_active(target)
        if target:
            if self.canvas.is_cropping() or self._is_crop_visible():
                self._cancel_crop(relayout=False)
            self._set_chrome_visible(True, keep_titlebar=True, instant=True)
            self._idle_timer.stop()
            gal.set_images(self._image_list, self._current_path)
            if self._filmstrip is not None:
                self._filmstrip.hide()
            if self._info_panel is not None:
                self._info_panel.hide()
            if self._anim_bar is not None:
                self._anim_bar.hide()
            if self._video_bar is not None:
                self._video_bar.hide()
            if self._video_preview_popup is not None:
                self._video_preview_popup.hide()
            if self._ocr_panel is not None:
                self._ocr_panel.hide()
        else:
            self._sync_filmstrip_state()
            if self._info_panel_open:
                self.info_panel.show()
                self._refresh_info_panel(force=True)
            if self.canvas.is_animated():
                self.anim_bar.show()
            if self._active_video_path or self._live_video_path:
                self.video_bar.show()
            if self._cfg.auto_hide_ui:
                self._set_chrome_visible(False, instant=True)
            self._focus_canvas()
            QTimer.singleShot(0, self._focus_canvas)
        self._layout_overlays()

    def _on_gallery_image_selected(self, path: str) -> None:
        self.toggle_gallery(False)
        norm = os.path.normpath(path)
        if norm in self._image_list:
            self.goto_index(self._image_list.index(norm))
        else:
            self.open_path(norm)

    def _on_sort_changed(self, mode: str, desc: bool) -> None:
        self._cfg.sort_mode = mode
        self._cfg.sort_descending = desc
        self._cfg_mgr.save()
        self._rescan_current_folder()

    def _on_recursive_changed(self, recursive: bool) -> None:
        self._cfg.recursive_scan = recursive
        self._active_recursive = recursive
        self._cfg_mgr.save()
        self._rescan_current_folder()

    def _on_gallery_thumb_size_changed(self, size: int) -> None:
        self._cfg.gallery_thumb_size = size
        self._cfg_mgr.save()

    def _rescan_current_folder(self) -> None:
        if not self._current_folder:
            return
        cur = self._current_path
        self._image_list = scan_folder(
            self._current_folder,
            recursive=self._active_recursive,
            sort_mode=self._cfg.sort_mode,
            descending=self._cfg.sort_descending,
        )
        if cur and cur in self._image_list:
            self._current_index = self._image_list.index(cur)
        elif self._image_list:
            self._current_index = 0
        else:
            self._current_index = -1

        if self._filmstrip is not None:
            self._filmstrip.set_images(self._image_list, max(0, self._current_index))
        if self._gallery is not None:
            self._gallery.set_images(self._image_list, cur)
        if self._current_index >= 0 and self._current_loaded:
            self.titlebar.update_info(
                os.path.basename(self._image_list[self._current_index]),
                self._current_index,
                len(self._image_list),
                f"{self._current_loaded.original_width} × {self._current_loaded.original_height} · {self._current_loaded.format_label}",
            )

    def toggle_info_panel(self, force: bool | None = None) -> None:
        cur_vis = self._is_info_visible()
        target = (not cur_vis) if force is None else force
        self._info_panel_open = target
        self._cfg.show_info_panel = False
        if target:
            self.info_panel.show()
            self.info_panel.raise_()
        elif self._info_panel is not None:
            self._info_panel.hide()
        self.toolbar.btn_info.set_active(target)
        self._layout_overlays()
        if target:
            self._refresh_info_panel(force=True)

    def _on_filmstrip_size_committed(self, size: int) -> None:
        self._cfg.filmstrip_thumb_size = size
        self._cfg_mgr.save()

    def _on_info_width_committed(self, width: int) -> None:
        self._cfg.info_panel_width = width
        self._cfg_mgr.save()

    def _on_info_hist_toggled(self, expanded: bool) -> None:
        self._cfg.info_histogram_expanded = expanded
        self._cfg_mgr.save()

    def _refresh_info_panel(self, force: bool = False) -> None:
        if self._info_panel is None or (not force and not self._info_panel_open and not self._is_info_visible()):
            return
        from ..core.metadata import compute_histogram, extract_metadata

        qimg = self._get_current_video_qimage()
        if qimg.isNull() and not self._current_path:
            self.info_panel.show_empty_state()
            return
        fmt = self._current_loaded.format_label if self._current_loaded else ""
        meta = extract_metadata(self._current_path, qimg, fmt)
        hist = compute_histogram(qimg) if not qimg.isNull() else None
        media_extra = None
        if self._active_video_meta is not None:
            from ..core.media_engine import format_video_info_rows

            media_extra = format_video_info_rows(self._active_video_meta, is_live=bool(self._live_video_path))
        is_vid = bool(self._current_path and is_video_file(self._current_path))
        is_live = bool(self._live_video_path)
        self.info_panel.update_metadata(meta, hist, media_extra=media_extra, is_video=is_vid, is_live=is_live)

    # ------------------------------------------------------------------
    # Video & Live Photo Playback, Frame/Second Stepping, Apple Photos Scrub
    # ------------------------------------------------------------------
    def _ensure_scrub_engine(self) -> "VideoScrubEngine":
        if self._scrub_engine is None:
            from ..core.media_engine import VideoScrubEngine

            self._scrub_engine = VideoScrubEngine(self)
            self._scrub_engine.filmstrip_slot_ready.connect(self._on_video_filmstrip_slot)
            self._scrub_engine.preview_ready.connect(self._on_video_preview_ready)
            self._scrub_engine.paused_frame_ready.connect(self._on_video_paused_frame)
        return self._scrub_engine

    def _get_current_video_qimage(self) -> QImage:
        qimg = self.canvas.get_current_transformed_qimage()
        if not qimg.isNull():
            return qimg
        if self._current_loaded is not None and not self._current_loaded.qimage.isNull():
            return self._current_loaded.qimage
        return QImage()

    def _ensure_media_player(self) -> None:
        if self._media_player is not None:
            return
        from PySide6.QtMultimedia import QAudioOutput, QMediaPlayer, QVideoSink

        self._media_player = QMediaPlayer(self)
        self._audio_output = QAudioOutput(self)
        init_vol = max(0.0, min(1.0, self._cfg.video_volume / 100.0))
        self._audio_output.setVolume(init_vol)
        self._audio_output.setMuted(bool(self._cfg.video_muted))

        # Keep video output strictly in the alien QVideoSink -> ImageCanvas pipeline to avoid native child HWND
        # glitches and toolbar click loss inside our WA_TranslucentBackground frameless DWM window.
        self._video_sink = QVideoSink(self)
        self._media_player.setAudioOutput(self._audio_output)
        self._media_player.setVideoSink(self._video_sink)
        self._media_player.setLoops(QMediaPlayer.Loops.Infinite)
        self._video_sink.videoFrameChanged.connect(self._on_video_frame)
        self._media_player.positionChanged.connect(self._on_video_position)
        self._media_player.durationChanged.connect(self._on_video_duration)
        self._media_player.playbackStateChanged.connect(self._on_video_state)
        self._media_player.errorOccurred.connect(self._on_media_player_error)

    def _stop_video(self) -> None:
        self._video_gen += 1
        self._video_scrubbing = False
        self._was_playing_before_scrub = False
        self._pending_seek_ms = None
        self._video_fallback_stage = 0
        self._video_null_frame_count = 0
        self._pending_video_frame = None
        self._video_present_scheduled = False
        self._video_info_refreshed_gen = -1
        self._backdrop_rev = -1
        self._backdrop_last_ms = 0.0
        if hasattr(self, "_video_present_timer"):
            self._video_present_timer.stop()
        if hasattr(self, "_seek_throttle_timer"):
            self._seek_throttle_timer.stop()
        if self._scrub_engine is not None:
            self._scrub_engine.stop()
        if self._video_preview_popup is not None:
            self._video_preview_popup.hide()
            self._video_preview_popup.clear_image()
        self._active_video_path = None
        self._live_video_path = None
        self._live_playing = False
        self._active_video_meta = None
        self.canvas.set_video_playing(False)
        self.canvas.set_video_mode(False)
        if self._media_player is not None:
            try:
                self._media_player.stop()
                self._media_player.setSource(QUrl())
            except Exception:
                pass
        if self._video_bar is not None:
            self._video_bar.set_playing(False)
            self._video_bar.set_live_state(is_live=False, active=False)
            self._video_bar.clear_filmstrip()
            self._video_bar.hide()
        self._sync_window_backdrop()

    def _start_video(self, path: str, is_live: bool = False, autoplay: bool = True) -> None:
        from ..core.media_engine import VideoMeta, probe_video

        self._ensure_media_player()
        self._active_video_path = path
        self._video_fallback_stage = 0
        self._video_null_frame_count = 0
        self._pending_video_frame = None
        self._video_present_scheduled = False
        self._backdrop_rev = -1
        self._backdrop_last_ms = 0.0
        self._sync_window_backdrop()
        meta = None
        if (
            not is_live
            and self._current_loaded is not None
            and isinstance(getattr(self._current_loaded, "video_meta", None), VideoMeta)
            and os.path.normpath(self._current_loaded.path) == os.path.normpath(path)
        ):
            meta = self._current_loaded.video_meta
        self._active_video_meta = meta or probe_video(path)
        self.canvas.set_video_mode(True)
        bar = self.video_bar
        bar.configure(
            self._active_video_meta.duration_ms,
            self._active_video_meta.fps,
            self._active_video_meta.frame_count,
            is_live=is_live,
        )
        bar.clear_filmstrip()
        bar.set_live_state(is_live=is_live, active=is_live)
        vol = max(0.0, min(1.0, self._cfg.video_volume / 100.0))
        muted = bool(self._cfg.video_muted)
        if self._audio_output:
            self._audio_output.setVolume(vol)
            self._audio_output.setMuted(muted)
        bar.set_volume(vol, muted)
        bar.setVisible(not self._is_gallery_visible())
        self._video_gen = self._ensure_scrub_engine().start_video(path, self._active_video_meta.duration_ms)
        self._media_player.setSource(QUrl.fromLocalFile(path))
        if autoplay:
            self._media_player.play()
        self._layout_overlays()

    def _prepare_live_photo(self, live_vid_path: str) -> None:
        from ..core.media_engine import probe_video

        self._live_video_path = live_vid_path
        self._live_playing = False
        self._active_video_meta = probe_video(live_vid_path)
        bar = self.video_bar
        bar.configure(
            self._active_video_meta.duration_ms,
            self._active_video_meta.fps,
            self._active_video_meta.frame_count,
            is_live=True,
        )
        bar.clear_filmstrip()
        bar.set_playing(False)
        bar.setVisible(not self._is_gallery_visible())
        self._video_gen = self._ensure_scrub_engine().start_video(live_vid_path, self._active_video_meta.duration_ms)

    def toggle_live_playback(self) -> None:
        if not self._live_video_path:
            return
        if not self._live_playing:
            self._live_playing = True
            self._start_video(self._live_video_path, is_live=True, autoplay=True)
        else:
            if hasattr(self, "_video_present_timer"):
                self._video_present_timer.stop()
            if hasattr(self, "_seek_throttle_timer"):
                self._seek_throttle_timer.stop()
            self._pending_video_frame = None
            self._video_present_scheduled = False
            self._video_null_frame_count = 0
            self._video_fallback_stage = 0
            self._backdrop_rev = -1
            self._backdrop_last_ms = 0.0
            if self._media_player is not None:
                try:
                    self._media_player.stop()
                    self._media_player.setSource(QUrl())
                except Exception:
                    pass
            self._active_video_path = None
            self._live_playing = False
            self.canvas.set_video_mode(False)
            self._sync_window_backdrop()
            if self._video_bar is not None:
                self._video_bar.set_live_state(is_live=True, active=False)
                self._video_bar.set_playing(False)
            if self._current_loaded and not self._current_loaded.qimage.isNull():
                was_fit = self.canvas._fit_mode
                was_fill = self.canvas._fill_auto_mode
                prev_sz = self.canvas.image_size()
                prev_zoom = self.canvas.get_zoom()
                prev_offset = QPointF(self.canvas._offset)
                self.canvas.set_image(
                    self._current_loaded.qimage,
                    path=self._current_loaded.path,
                    apply_strategy=was_fit,
                )
                if was_fit and was_fill:
                    self.canvas._fill_auto_mode = True
                    self.canvas.refit_if_auto()
                elif not was_fit and not prev_sz.isEmpty() and self._current_loaded.qimage.width() > 0:
                    self.canvas._zoom = max(
                        self.canvas.MIN_ZOOM,
                        min(
                            self.canvas.MAX_ZOOM,
                            prev_zoom * (prev_sz.width() / float(self._current_loaded.qimage.width())),
                        ),
                    )
                    self.canvas._offset = prev_offset
                    self.canvas._fit_mode = False
                    self.canvas._fill_auto_mode = False
                    self.canvas._clamp_offset()
                    self.canvas.zoom_changed.emit(self.canvas._zoom)
                    self.canvas.update()
            self._layout_overlays()

    def _ensure_live_activated_paused(self) -> str | None:
        if self._active_video_path:
            return self._active_video_path
        if self._live_video_path:
            self._live_playing = True
            self._start_video(self._live_video_path, is_live=True, autoplay=False)
            return self._live_video_path
        return None

    def toggle_video_play(self) -> None:
        if self._live_video_path and not self._live_playing:
            self.toggle_live_playback()
            return
        if not self._media_player or not self._active_video_path:
            return
        from PySide6.QtMultimedia import QMediaPlayer

        if self._media_player.playbackState() == QMediaPlayer.PlaybackState.PlayingState:
            self._media_player.pause()
        else:
            self._media_player.play()

    def _get_video_duration_ms(self) -> int:
        d = self._media_player.duration() if self._media_player else 0
        if d <= 0 and self._active_video_meta:
            d = self._active_video_meta.duration_ms
        return max(0, int(d))

    def step_video_seconds(self, delta_sec: float) -> None:
        vpath = self._ensure_live_activated_paused()
        if not vpath or not self._media_player:
            return
        from PySide6.QtMultimedia import QMediaPlayer

        dur = self._get_video_duration_ms()
        new_ms = max(0, min(dur, int(self._media_player.position() + round(delta_sec * 1000.0))))
        paused = self._media_player.playbackState() != QMediaPlayer.PlaybackState.PlayingState
        self._media_player.setPosition(new_ms)
        if self._video_bar is not None:
            self._video_bar.set_position(new_ms)
        if paused:
            self._ensure_scrub_engine().request_preview(new_ms, max(1, dur), paused_canvas=True)

    def step_video_frames(self, delta_frames: int) -> None:
        vpath = self._ensure_live_activated_paused()
        if not vpath or not self._media_player:
            return
        self._media_player.pause()
        fps = self._active_video_meta.fps if (self._active_video_meta and self._active_video_meta.fps > 0) else 30.0
        step_ms = max(1, int(round(1000.0 / fps)))
        dur = self._get_video_duration_ms()
        new_ms = max(0, min(dur, int(self._media_player.position() + delta_frames * step_ms)))
        self._media_player.setPosition(new_ms)
        if self._video_bar is not None:
            self._video_bar.set_position(new_ms)
        self._ensure_scrub_engine().request_preview(new_ms, max(1, dur), paused_canvas=True)

    def seek_video_ms(self, pos_ms: int) -> None:
        vpath = self._ensure_live_activated_paused()
        if not vpath or not self._media_player:
            return
        from PySide6.QtMultimedia import QMediaPlayer

        dur = self._get_video_duration_ms()
        t_ms = max(0, min(dur, int(pos_ms))) if dur > 0 else max(0, int(pos_ms))
        paused = self._media_player.playbackState() != QMediaPlayer.PlaybackState.PlayingState
        self._media_player.setPosition(t_ms)
        if self._video_bar is not None:
            self._video_bar.set_position(t_ms)
        if paused:
            self._ensure_scrub_engine().request_preview(t_ms, max(1, dur), paused_canvas=True)

    def _on_video_scrub_pressed(self, pos_ms: int) -> None:
        vpath = self._ensure_live_activated_paused()
        if not vpath or not self._media_player:
            return
        from PySide6.QtMultimedia import QMediaPlayer

        self._was_playing_before_scrub = self._media_player.playbackState() == QMediaPlayer.PlaybackState.PlayingState
        self._media_player.pause()
        self._media_player.setPosition(pos_ms)
        self._show_scrubber_preview(pos_ms, anchor_x_in_bar=None, scrubbing=False)

    def _on_video_scrubbing_changed(self, active: bool) -> None:
        self._video_scrubbing = bool(active)
        if active:
            self._idle_timer.stop()
        self._layout_overlays()

    def _on_video_scrub_moved(self, pos_ms: int, anchor_x_in_bar: int) -> None:
        self._pending_seek_ms = max(0, int(pos_ms))
        if not self._seek_throttle_timer.isActive():
            self._seek_throttle_timer.start(180)
        self._show_scrubber_preview(pos_ms, anchor_x_in_bar=anchor_x_in_bar, scrubbing=True)

    def _flush_throttled_seek(self) -> None:
        if self._pending_seek_ms is not None and self._media_player is not None and self._active_video_path:
            ms = self._pending_seek_ms
            self._pending_seek_ms = None
            self._media_player.setPosition(ms)

    def _on_video_scrub_finished(self, final_ms: int) -> None:
        self._seek_throttle_timer.stop()
        self._pending_seek_ms = None
        if self._video_preview_popup is not None:
            self._video_preview_popup.hide()
        vpath = self._ensure_live_activated_paused()
        if not vpath or not self._media_player:
            return
        dur = self._get_video_duration_ms()
        t_ms = max(0, min(dur, int(final_ms))) if dur > 0 else max(0, int(final_ms))
        self._media_player.setPosition(t_ms)
        if self._video_bar is not None:
            self._video_bar.set_position(t_ms)
        if self._was_playing_before_scrub:
            self._was_playing_before_scrub = False
            self._media_player.play()
        else:
            self._ensure_scrub_engine().request_preview(t_ms, max(1, dur), paused_canvas=True)

    def _on_video_hover_preview(self, pos_ms: int, anchor_x_in_bar: int) -> None:
        if self._video_scrubbing or self._is_gallery_visible():
            return
        self._show_scrubber_preview(pos_ms, anchor_x_in_bar=anchor_x_in_bar, scrubbing=False)

    def _on_video_hover_cleared(self) -> None:
        if not self._video_scrubbing and self._video_preview_popup is not None:
            self._video_preview_popup.hide()

    def _show_scrubber_preview(self, pos_ms: int, anchor_x_in_bar: int | None, scrubbing: bool) -> None:
        if self._video_bar is None or not self._video_bar.isVisible() or self._is_gallery_visible():
            return
        dur = self._get_video_duration_ms()
        if dur <= 0:
            return
        eng = self._ensure_scrub_engine()
        cached = eng.request_preview(pos_ms, dur, paused_canvas=False)
        preview_img = cached if (cached is not None and not cached.isNull()) else self._video_bar.filmstrip_fallback(pos_ms)
        frame_no = self._video_bar.frame_number_for_ms(pos_ms)
        anchor_in_win = (
            self._video_bar.x() + anchor_x_in_bar
            if anchor_x_in_bar is not None
            else self._video_bar.playhead_x_in_parent(pos_ms)
        )
        info_w = self._info_panel.width() if self._is_info_visible() else 0
        canvas_w = max(120, self.width() - info_w)
        self.video_preview_popup.show_preview(
            preview_img,
            pos_ms,
            frame_no,
            anchor_in_win,
            self._video_bar.y(),
            canvas_w,
            scrubbing=scrubbing,
        )

    def _on_video_filmstrip_slot(self, gen: int, slot_idx: int, qimg: QImage) -> None:
        if gen == self._video_gen and self._video_bar is not None:
            self._video_bar.set_filmstrip_slot(slot_idx, qimg)

    def _on_video_preview_ready(self, gen: int, time_ms: int, qimg: QImage) -> None:
        if gen == self._video_gen and self._video_preview_popup is not None and self._video_preview_popup.isVisible():
            self._video_preview_popup.update_frame(qimg)

    def _on_video_paused_frame(self, gen: int, time_ms: int, qimg: QImage) -> None:
        if gen != self._video_gen or qimg.isNull():
            return
        if self._media_player is not None:
            from PySide6.QtMultimedia import QMediaPlayer

            if self._media_player.playbackState() == QMediaPlayer.PlaybackState.PlayingState:
                return
        if self._active_video_path:
            self.canvas.set_video_frame(qimg, reset_view=False)

    def _trigger_video_compat_fallback(self, *, force_transcode: bool = False) -> None:
        target_stage = 2 if force_transcode else 1
        if not self._active_video_path or self._video_fallback_stage >= target_stage:
            return
        self._video_fallback_stage = target_stage
        self._video_null_frame_count = 0
        self.show_toast("正在兼容解码该视频格式…", 2200)
        if self._video_compat_worker is not None and self._video_compat_worker.isRunning():
            self._retired_compat_workers.append(self._video_compat_worker)
        worker = _VideoCompatWorker(
            self._video_gen,
            self._active_video_path,
            force_transcode=force_transcode,
            parent=self,
        )
        worker.ready.connect(self._on_video_compat_ready)
        worker.finished.connect(lambda w=worker: self._cleanup_compat_worker(w))
        self._video_compat_worker = worker
        worker.start()

    def _on_media_player_error(self, _error, _error_str: str = "") -> None:
        self._trigger_video_compat_fallback(force_transcode=(self._video_fallback_stage >= 1))

    def _cleanup_compat_worker(self, worker: _VideoCompatWorker) -> None:
        if worker in self._retired_compat_workers:
            self._retired_compat_workers.remove(worker)
        if worker is self._video_compat_worker and not worker.isRunning():
            self._video_compat_worker = None
        worker.deleteLater()

    def _on_video_compat_ready(self, gen: int, orig_path: str, compat_mp4: str) -> None:
        if gen != self._video_gen or not self._active_video_path:
            return
        if os.path.normpath(self._active_video_path) != os.path.normpath(orig_path):
            return
        if compat_mp4 and os.path.exists(compat_mp4) and self._media_player is not None:
            self._media_player.setSource(QUrl.fromLocalFile(compat_mp4))
            self._media_player.play()
        else:
            self.show_toast("当前视频编码暂不支持直接播放", 2400)

    def set_video_rate(self, rate: float) -> None:
        if self._media_player:
            self._media_player.setPlaybackRate(float(rate))

    def set_video_volume(self, volume: float) -> None:
        v = max(0.0, min(1.0, float(volume)))
        self._cfg.video_volume = int(round(v * 100))
        self._cfg.video_muted = v <= 0.001
        self._cfg_mgr.save()
        if self._audio_output:
            self._audio_output.setVolume(v)
            self._audio_output.setMuted(bool(self._cfg.video_muted))
        if self._video_bar is not None:
            self._video_bar.set_volume(v, bool(self._cfg.video_muted))

    def toggle_video_mute(self) -> None:
        muted = not bool(self._cfg.video_muted)
        if not muted and self._cfg.video_volume <= 0:
            self._cfg.video_volume = 70
        self._cfg.video_muted = muted
        self._cfg_mgr.save()
        if self._audio_output:
            self._audio_output.setVolume(self._cfg.video_volume / 100.0)
            self._audio_output.setMuted(muted)
        if self._video_bar is not None:
            self._video_bar.set_volume(self._cfg.video_volume / 100.0, muted)

    def capture_video_frame(self, mode: str = "save") -> None:
        qimg = self._get_current_video_qimage()
        if qimg.isNull():
            self.show_toast("当前没有可截取的画面帧")
            return
        if mode == "copy":
            QGuiApplication.clipboard().setImage(qimg)
            self.show_toast("已复制当前画面帧到剪贴板")
            return
        if mode == "pin":
            from .pin_window import PinImageWindow

            title = f"{os.path.basename(self._current_path)} (截帧)" if self._current_path else "视频截帧"
            pin = PinImageWindow(qimg, title=title)
            pin.closed.connect(self._on_pin_closed)
            center = self.geometry().center()
            pin.move(center.x() - pin.width() // 2, center.y() - pin.height() // 2)
            pin.show()
            self._pin_windows.append(pin)
            self.show_toast("已将当前画面帧贴图到桌面")
            return

        from ..core.crop_engine import save_exported_qimage, unique_output_path

        default_dir = self._current_folder or (os.path.dirname(self._current_path) if self._current_path else str(Path.home() / "Pictures"))
        stem = Path(self._current_path).stem if self._current_path else "WhiteSee_截帧"
        pos_ms = self._media_player.position() if self._media_player else 0
        fps = self._active_video_meta.fps if (self._active_video_meta and self._active_video_meta.fps > 0) else 30.0
        frame_no = max(1, int(round((pos_ms / 1000.0) * fps)) + 1)
        dest = unique_output_path(default_dir, f"{stem}_帧{frame_no}", "png")
        ok, msg = save_exported_qimage(qimg, dest, fmt="png")
        if ok:
            self.show_toast(f"已截取当前帧：{os.path.basename(msg)}", 1800)
        else:
            self.show_toast(msg, 2000)

    def _on_video_frame(self, frame) -> None:
        if not self._active_video_path:
            return
        if self._live_video_path and not self._live_playing:
            return
        if not frame.isValid():
            return
        self._pending_video_frame = frame
        if not self._video_present_scheduled:
            self._video_present_scheduled = True
            self._video_present_timer.start(0)

    def _present_pending_video_frame(self) -> None:
        self._video_present_scheduled = False
        frame = self._pending_video_frame
        self._pending_video_frame = None
        if frame is None or not self._active_video_path:
            return
        if self._live_video_path and not self._live_playing:
            return
        if not frame.isValid():
            return
        t0 = time.perf_counter()
        qimg = _video_frame_to_qimage(frame)
        frame = None
        if qimg.isNull():
            self._video_null_frame_count += 1
            if self._video_null_frame_count >= 5 and self._video_fallback_stage < 2:
                self._trigger_video_compat_fallback(force_transcode=True)
            return
        self._video_null_frame_count = 0
        self.canvas.set_video_frame(qimg, reset_view=False)
        self._last_video_present_cost_ms = (time.perf_counter() - t0) * 1000.0
        if (
            self._video_info_refreshed_gen != self._video_gen
            and (self._info_panel_open or self._is_info_visible())
            and self._info_panel is not None
            and self._info_panel.histogram._data is None
        ):
            self._video_info_refreshed_gen = self._video_gen
            self._refresh_info_panel(force=True)

    def _on_video_position(self, pos_ms: int) -> None:
        if self._video_bar is None or not self._video_bar.isVisible():
            return
        fade_entry = self._fade_map.get(self._video_bar)
        if fade_entry is not None:
            eff = fade_entry[0]
            if eff.isEnabled() and eff.opacity() < 0.02:
                return
        now = time.monotonic()
        if (now - self._last_pos_ui_ts) < 0.065 and not self._video_scrubbing:
            return
        self._last_pos_ui_ts = now
        self._video_bar.set_position(pos_ms)

    def _on_video_duration(self, dur_ms: int) -> None:
        if self._video_bar is not None and dur_ms > 0:
            prev_dur = self._active_video_meta.duration_ms if self._active_video_meta else 0
            fps = self._active_video_meta.fps if self._active_video_meta else 30.0
            fc = max(1, int(round((dur_ms / 1000.0) * fps)))
            if self._active_video_meta is not None:
                self._active_video_meta.duration_ms = dur_ms
                self._active_video_meta.frame_count = fc
            self._video_bar._duration_ms = int(dur_ms)
            self._video_bar._total_frames = fc
            self._video_bar.scrubber.set_duration_ms(int(dur_ms))
            vpath = self._active_video_path or self._live_video_path
            if prev_dur <= 0 and vpath:
                self._video_gen = self._ensure_scrub_engine().start_video(vpath, dur_ms)

    def _on_video_state(self, state) -> None:
        from PySide6.QtMultimedia import QMediaPlayer

        playing = state == QMediaPlayer.PlaybackState.PlayingState
        self.canvas.set_video_playing(playing)
        if self._video_bar is not None:
            self._video_bar.set_playing(playing)
            if playing:
                if (self._cfg.auto_hide_ui or self._cfg.auto_hide_video_controls) and not self._temp_bar_pinned and not self._video_bar_menu_open:
                    self._idle_timer.start(1800)
            else:
                self._set_widget_fade(self._video_bar, True)

    # ------------------------------------------------------------------
    # GitHub Releases Hot Update Checker & Downloader
    # ------------------------------------------------------------------
    def show_whats_new_dialog(self, parent_widget: QWidget | None = None) -> None:
        from .update_dialog import UpdateDialog

        dlg = UpdateDialog(__version__, self._cfg, mode="whats_new", parent=parent_widget or self)
        dlg.preferences_changed.connect(self._on_update_preferences_changed)
        dlg.ignore_version_requested.connect(self._on_ignore_update_version)
        dlg.exec()

    def check_for_updates(self, manual: bool = True, parent_widget: QWidget | None = None) -> None:
        if manual:
            from .update_dialog import UpdateDialog

            dlg = UpdateDialog(__version__, self._cfg, mode="checking", parent=parent_widget or self)
            dlg.preferences_changed.connect(self._on_update_preferences_changed)
            dlg.ignore_version_requested.connect(self._on_ignore_update_version)
            dlg.exec()
            return

        if self._closing or not self.isVisible():
            return
        if not self._cfg.auto_check_updates or self._cfg.mute_update_prompts:
            return
        if self._update_thread is not None and self._update_thread.isRunning():
            return
        from .update_dialog import UpdateCheckThread

        self._update_thread = UpdateCheckThread(__version__, self)
        self._update_thread.result_ready.connect(self._on_update_check_done)
        self._update_thread.start()

    def _on_update_check_done(self, info, err: str) -> None:
        if self._closing or not self.isVisible():
            return
        if err or info is None or not getattr(info, "is_newer", False):
            return
        if self._cfg.mute_update_prompts or info.version == self._cfg.ignored_update_version:
            return
        from .update_dialog import UpdateDialog

        dlg = UpdateDialog(__version__, self._cfg, info=info, mode="available", parent=self)
        dlg.preferences_changed.connect(self._on_update_preferences_changed)
        dlg.ignore_version_requested.connect(self._on_ignore_update_version)
        dlg.exec()

    def _on_update_preferences_changed(self, auto_check: bool, mute_prompts: bool) -> None:
        self._cfg.auto_check_updates = auto_check
        self._cfg.mute_update_prompts = mute_prompts
        self._cfg_mgr.save()

    def _on_ignore_update_version(self, ver: str) -> None:
        self._cfg.ignored_update_version = ver
        self._cfg_mgr.save()
        self.show_toast(f"已忽略 v{ver} 更新提醒")

    def toggle_slideshow(self) -> None:
        if len(self._image_list) <= 1:
            self.show_toast("当前目录仅有一张图片")
            return
        self._slideshow_active = not self._slideshow_active
        self.toolbar.btn_slide.set_active(self._slideshow_active)
        if self._slideshow_active:
            self._slideshow_timer.start(int(self._cfg.slideshow_interval_sec * 1000))
            self.show_toast(f"开始幻灯片播放（每 {self._cfg.slideshow_interval_sec:.1f} 秒）")
        else:
            self._slideshow_timer.stop()
            self.show_toast("已停止幻灯片播放")

    def copy_image_to_clipboard(self) -> None:
        qimg = self._get_current_video_qimage()
        if qimg.isNull():
            return
        QGuiApplication.clipboard().setImage(qimg)
        self.show_toast("已复制图片到剪贴板")

    def _copy_current_path(self) -> None:
        if self._current_path:
            QGuiApplication.clipboard().setText(self._current_path)
            self.show_toast("已复制文件路径")

    def _reveal_current(self) -> None:
        if self._current_path:
            reveal_in_explorer(self._current_path)

    def delete_current_image(self) -> None:
        if self._current_path:
            self._delete_image_path(self._current_path)

    def _delete_image_path(self, path: str) -> None:
        norm = os.path.normpath(path)
        if not os.path.exists(norm):
            return
        is_current = bool(self._current_path and os.path.normpath(self._current_path) == norm)
        if is_current and (self.canvas.is_cropping() or self._is_crop_visible()):
            self._cancel_crop(relayout=False)
        if self._cfg.confirm_delete:
            ans = QMessageBox.question(
                self,
                "移至回收站",
                f"确定要将「{os.path.basename(norm)}」移至回收站吗？",
                QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            )
            if ans != QMessageBox.StandardButton.Yes:
                return

        if self._scrub_engine is not None and (
            (self._active_video_path and os.path.normpath(self._active_video_path) == norm)
            or (self._live_video_path and os.path.normpath(self._live_video_path) == norm)
        ):
            self._stop_video()
            self._scrub_engine.release_file()

        ok, err = move_to_recycle_bin(norm)
        if not ok:
            self.show_toast(f"删除失败：{err}", 2000)
            return

        self._cache.invalidate(norm)
        if norm in self._image_list:
            idx = self._image_list.index(norm)
            self._image_list.pop(idx)
            if self._gallery is not None:
                self._gallery.set_images(self._image_list, None if is_current else self._current_path)
            if is_current:
                if self._image_list:
                    self.goto_index(min(idx, len(self._image_list) - 1))
                    self._sync_filmstrip_state(repopulate=True)
                else:
                    self._current_path = None
                    self._current_index = -1
                    self.canvas.clear_image()
                    self._refresh_welcome_recent()
                    self.titlebar.update_info("WhiteSee", -1, 0, "")
                    self.titlebar.update_zoom(1.0, False)
                    if self._anim_bar is not None:
                        self._anim_bar.hide()
                    self._sync_filmstrip_state()
                    self._set_chrome_visible(not self._cfg.auto_hide_ui, keep_titlebar=True, instant=True)
                    self._layout_overlays()
            elif self._current_path and os.path.normpath(self._current_path) in self._image_list:
                self._current_index = self._image_list.index(os.path.normpath(self._current_path))
                self._sync_filmstrip_state(repopulate=True)
        self.show_toast("已移至回收站")

    def _copy_image_from_path(self, path: str) -> None:
        norm = os.path.normpath(path)
        if self._current_path and os.path.normpath(self._current_path) == norm:
            self.copy_image_to_clipboard()
            return
        loaded = load_image_sync(norm)
        if loaded.error or loaded.qimage.isNull():
            self.show_toast("读取图片失败")
            return
        QGuiApplication.clipboard().setImage(loaded.qimage)
        self.show_toast("已复制图片到剪贴板")

    def _rename_image_path(self, path: str) -> None:
        norm = os.path.normpath(path)
        if not os.path.exists(norm):
            return
        old_name = os.path.basename(norm)
        new_name, ok = QInputDialog.getText(self, "重命名图片", "请输入新文件名：", text=old_name)
        new_name = new_name.strip()
        if not ok or not new_name or new_name == old_name:
            return
        if any(sep in new_name for sep in ("/", "\\", ":", "*", "?", '"', "<", ">", "|")):
            self.show_toast("文件名包含非法字符")
            return
        dst = os.path.normpath(os.path.join(os.path.dirname(norm), new_name))
        if os.path.exists(dst):
            self.show_toast("目标文件已存在")
            return
        was_active_video = bool(self._active_video_path and os.path.normpath(self._active_video_path) == norm)
        if self._scrub_engine is not None and (
            was_active_video or (self._live_video_path and os.path.normpath(self._live_video_path) == norm)
        ):
            self._stop_video()
            self._scrub_engine.release_file()
        try:
            os.rename(norm, dst)
        except OSError as exc:
            self.show_toast(f"重命名失败：{exc}", 2000)
            return

        self._cache.invalidate(norm)
        is_current = bool(self._current_path and os.path.normpath(self._current_path) == norm)
        if norm in self._image_list:
            idx = self._image_list.index(norm)
            self._image_list[idx] = dst
        if is_current:
            self._current_path = dst
            self._pending_path = dst
            self.setWindowTitle(f"{os.path.basename(dst)} - WhiteSee")
            if self._current_loaded:
                self._current_loaded.path = dst
                meta_str = f"{self._current_loaded.original_width} × {self._current_loaded.original_height} · {self._current_loaded.format_label}"
                self.titlebar.update_info(os.path.basename(dst), self._current_index, len(self._image_list), meta_str)
            self._refresh_info_panel()
        if self._filmstrip is not None:
            self._filmstrip.set_images(self._image_list, max(0, self._current_index))
        if self._gallery is not None:
            self._gallery.set_images(self._image_list, self._current_path)
        self.show_toast(f"已重命名为 {os.path.basename(dst)}")

    def _show_thumb_context_menu(self, path: str, global_pos: QPoint) -> None:
        norm = os.path.normpath(path)
        menu = QMenu(self)
        menu.addAction("查看此图", lambda: self._on_gallery_image_selected(norm))
        menu.addAction("设为 A/B 对比对象", lambda: self.toggle_compare(secondary_path=norm))
        menu.addAction("在新窗口打开", lambda: self.spawn_new_window.emit(norm))
        menu.addSeparator()
        menu.addAction("复制图片", lambda: self._copy_image_from_path(norm))
        menu.addAction("复制文件路径", lambda: (QGuiApplication.clipboard().setText(norm), self.show_toast("已复制文件路径")))
        menu.addAction("在资源管理器中显示", lambda: reveal_in_explorer(norm))
        menu.addSeparator()
        menu.addAction("重命名…", lambda: self._rename_image_path(norm))
        menu.addAction("移至回收站", lambda: self._delete_image_path(norm))
        menu.exec(global_pos)

    def _set_strategy(self, strategy: str) -> None:
        self._cfg.window_strategy = strategy
        self._cfg_mgr.save()
        self.canvas.set_strategy(strategy)
        self.titlebar.set_strategy(strategy)
        if self._current_loaded and not self._current_loaded.qimage.isNull():
            self.canvas.apply_initial_zoom()
            self._adapt_window_if_needed(
                self._current_loaded.original_width, self._current_loaded.original_height
            )
        self.show_toast(f"窗口策略：{WindowStrategy.LABELS.get(strategy, strategy)}")

    def _set_double_click_action(self, action: str) -> None:
        self._cfg.double_click_action = action
        self._cfg_mgr.save()
        self.titlebar.set_double_click_action(action)
        self.show_toast(f"双击图片：{DoubleClickAction.LABELS.get(action, action)}")

    def _set_opening_mode(self, mode: str) -> None:
        self._cfg.opening_mode = mode
        self._cfg_mgr.save()
        self.titlebar.set_opening_mode(mode)
        self.show_toast(f"打开方式：{OpeningMode.LABELS.get(mode, mode)}")

    def _on_image_double_clicked(self, anchor: QPointF, mods) -> None:
        action = self._cfg.double_click_action
        if mods & Qt.KeyboardModifier.ShiftModifier:
            action = (
                DoubleClickAction.SMART_ZOOM
                if action == DoubleClickAction.FULLSCREEN
                else DoubleClickAction.FULLSCREEN
            )

        if action == DoubleClickAction.FULLSCREEN:
            self.toggle_fullscreen()
        elif action == DoubleClickAction.ACTUAL_SIZE:
            z = self.canvas.toggle_fit_or_actual(anchor=anchor)
            self.show_toast(f"缩放 {round(z * 100)}%", 750)
        else:
            z = self.canvas.smart_zoom_toggle(anchor=anchor)
            self.show_toast(f"缩放 {round(z * 100)}%", 750)

    def toggle_always_on_top(self) -> None:
        self._cfg.always_on_top = not self._cfg.always_on_top
        self._cfg_mgr.save()
        flags = self.windowFlags()
        if self._cfg.always_on_top:
            flags |= Qt.WindowType.WindowStaysOnTopHint
        else:
            flags &= ~Qt.WindowType.WindowStaysOnTopHint
        self._unregister_global_hotkey()
        geo = self.geometry()
        self.setWindowFlags(flags)
        self.setGeometry(geo)
        self.show()
        self._sync_global_hotkey()
        self._sync_window_backdrop()
        self.titlebar.set_always_on_top(self._cfg.always_on_top)
        self.show_toast("窗口已置顶" if self._cfg.always_on_top else "已取消窗口置顶")

    def toggle_maximize(self) -> None:
        if self._is_fullscreen:
            self.toggle_fullscreen()
            return
        if self.isMaximized():
            self.showNormal()
            self.titlebar.set_maximized_state(False)
        else:
            self.showMaximized()
            self.titlebar.set_maximized_state(True)

    def toggle_fullscreen(self) -> None:
        if self._is_fullscreen:
            self._is_fullscreen = False
            self._cursor_hide_timer.stop()
            self.canvas.unsetCursor()
            self.showNormal()
            if self._normal_geometry:
                self.setGeometry(self._normal_geometry)
            self._sync_window_backdrop()
            self.toolbar.btn_full.set_icon_name("fullscreen")
            self.toolbar.btn_full.set_active(False)
        else:
            self._normal_geometry = self.geometry()
            self._is_fullscreen = True
            self.showFullScreen()
            self._sync_window_backdrop()
            self.toolbar.btn_full.set_icon_name("exit_fullscreen")
            self.toolbar.btn_full.set_active(True)
            self._cursor_hide_timer.start(2200)
        self._layout_overlays()
        self.canvas.refit_if_auto()
        self.update()

    def open_association_dialog(self) -> None:
        from .assoc_dialog import FileAssociationDialog

        dlg = FileAssociationDialog(self._cfg, self)
        dlg.associations_updated.connect(lambda _m: self._cfg_mgr.save())
        dlg.exec()
        self._cfg_mgr.save()

    def open_settings(self) -> None:
        from .settings_dialog import SettingsDialog

        dlg = SettingsDialog(self._cfg, self)
        dlg.settings_applied.connect(self._on_settings_saved)
        dlg.exec()

    def _on_settings_saved(self) -> None:
        self._cfg_mgr.save()
        self._active_recursive = bool(self._cfg.recursive_scan)
        self._apply_config_to_ui()
        if self._cfg.auto_hide_ui and self.canvas.has_image() and not self._is_gallery_visible():
            self._set_chrome_visible(False, instant=False)
        self._rescan_current_folder()
        if self._slideshow_active:
            self._slideshow_timer.start(int(self._cfg.slideshow_interval_sec * 1000))
        self.show_toast("设置已保存")

    def _on_anim_frame(self, cur: int, total: int) -> None:
        if self._anim_bar is not None:
            self._anim_bar.update_frame(cur, total)

    def _on_anim_state(self, playing: bool) -> None:
        if self._anim_bar is not None:
            self._anim_bar.set_playing(playing)

    def show_toast(self, text: str, duration_ms: int = 1250) -> None:
        self.toast.show_message(text, duration_ms)

    def _build_canvas_context_menu(self) -> QMenu:
        menu = QMenu(self)
        has_img = self.canvas.has_image()

        if has_img:
            sel_text = self.canvas.selected_ocr_text()
            line_text = self.canvas.ocr_line_text_at(self._last_context_canvas_pos)
            if sel_text:
                menu.addAction(
                    "复制选中文字 (Ctrl+C)",
                    lambda txt=sel_text: (QGuiApplication.clipboard().setText(txt), self.show_toast("已复制选中文字")),
                )
            elif line_text:
                menu.addAction(
                    "复制当前行文字",
                    lambda txt=line_text: (QGuiApplication.clipboard().setText(txt), self.show_toast("已复制当前行文字")),
                )
            if self.canvas.has_ocr_text():
                menu.addAction("全选图中文字 (Ctrl+A)", lambda: self.canvas.select_all_ocr_text())
                menu.addAction(
                    "复制全部识别文字",
                    lambda: (QGuiApplication.clipboard().setText(self.canvas.all_ocr_text()), self.show_toast("已复制全部识别文字")),
                )
                menu.addAction("查看识别全文… (O)", self.trigger_ocr)
                menu.addSeparator()
            menu.addAction("复制图片 (Ctrl+C)", self.copy_image_to_clipboard)
            menu.addAction(
                "退出全屏 (F)" if self._is_fullscreen else "切换全屏 (F)",
                self.toggle_fullscreen,
            )
            if self._active_video_path or self._live_video_path:
                cap_menu = menu.addMenu("截取当前画面帧")
                cap_menu.addAction("保存当前帧为 PNG…", lambda: self.capture_video_frame("save"))
                cap_menu.addAction("复制当前帧到剪贴板", lambda: self.capture_video_frame("copy"))
                cap_menu.addAction("将当前帧贴图到桌面", lambda: self.capture_video_frame("pin"))
            menu.addSeparator()

        file_menu = menu.addMenu("文件与打开")
        file_menu.addAction("打开图片或视频… (Ctrl+O)", self.open_file_dialog)
        file_menu.addAction("打开文件夹… (Ctrl+Shift+O)", self.open_folder_dialog)
        file_menu.addAction("粘贴剪贴板图片 (Ctrl+V)", self.paste_from_clipboard)
        file_menu.addAction("新建独立看图窗口 (Ctrl+N)", lambda: self.spawn_new_window.emit(""))
        if has_img and self._current_path:
            file_menu.addSeparator()
            file_menu.addAction("在资源管理器中显示", self._reveal_current)
            file_menu.addAction("复制文件路径", self._copy_current_path)
        file_menu.addSeparator()
        file_menu.addAction(
            ("✓  " if self._cfg.enable_recent_files else "    ") + "开启「最近打开」记录",
            self._toggle_recent_files_setting,
        )

        if has_img:
            view_menu = menu.addMenu("视图与缩放")
            view_menu.addAction("适应窗口 (0)", self.canvas.fit_to_window)
            view_menu.addAction("实际大小 1:1 (1)", lambda: self.canvas.set_actual_size())
            view_menu.addAction("定点智能放大 / 还原", lambda: self.canvas.smart_zoom_toggle())
            view_menu.addSeparator()

            st_menu = view_menu.addMenu("窗口适应策略")
            for k, lbl in WindowStrategy.LABELS.items():
                act = st_menu.addAction(("✓  " if k == self._cfg.window_strategy else "    ") + lbl)
                act.triggered.connect(lambda _c=False, key=k: self._set_strategy(key))

            dbl_menu = view_menu.addMenu("双击图片动作")
            for k, lbl in DoubleClickAction.LABELS.items():
                act = dbl_menu.addAction(("✓  " if k == self._cfg.double_click_action else "    ") + lbl)
                act.triggered.connect(lambda _c=False, key=k: self._set_double_click_action(key))

            open_menu = view_menu.addMenu("打开方式（多窗口）")
            for k, lbl in OpeningMode.LABELS.items():
                act = open_menu.addAction(("✓  " if k == self._cfg.opening_mode else "    ") + lbl)
                act.triggered.connect(lambda _c=False, key=k: self._set_opening_mode(key))

            tb_menu = view_menu.addMenu("底部工具栏")
            act_tb_auto = tb_menu.addAction(
                ("✓  " if self._cfg.auto_hide_ui else "    ") + "自动隐藏（鼠标在照片移动时显示）"
            )
            act_tb_auto.triggered.connect(lambda: self._set_toolbar_auto_hide(True))
            act_tb_always = tb_menu.addAction(
                ("✓  " if not self._cfg.auto_hide_ui else "    ") + "始终显示（一直在）"
            )
            act_tb_always.triggered.connect(lambda: self._set_toolbar_auto_hide(False))

            edit_menu = menu.addMenu("编辑与转换")
            edit_menu.addAction("裁剪与去透明边 (C)", self.toggle_crop_mode)
            act_undo = edit_menu.addAction("撤销上一步编辑 (Ctrl+Z)", self.undo_edit)
            act_undo.setEnabled(self.canvas.can_undo())
            edit_menu.addSeparator()
            edit_menu.addAction("向右旋转 90° (R)", self._rotate_cw)
            edit_menu.addAction("向左旋转 90° (L)", self._rotate_ccw)
            edit_menu.addAction("水平镜像 (H)", self._flip_h)
            edit_menu.addAction("垂直镜像 (V)", self._flip_v)
            edit_menu.addSeparator()
            edit_menu.addAction("格式转换与导出… (Ctrl+S)", self.export_current_image)
            edit_menu.addAction("批量转换与缩放… (Ctrl+Shift+S)", self.open_batch_convert_dialog)

        tools_menu = menu.addMenu("效率工具")
        if has_img:
            tools_menu.addAction("贴图/钉图到桌面 (P)", self.pin_current_image)
            tools_menu.addAction("离线 OCR 文字提取 (O)", self.trigger_ocr)
            tools_menu.addSeparator()
        tools_menu.addAction("剪贴板贴图 / 便签 (Ctrl+Alt+N)", self.pin_from_clipboard_global)
        tools_menu.addAction("新建桌面便签", lambda: self.new_sticky_note(""))

        panel_menu = menu.addMenu("面板与浏览")
        panel_menu.addAction("网格画廊 (G)", self.toggle_gallery)
        panel_menu.addAction("A/B 图片与视频对比 (B)", lambda: self.toggle_compare())
        panel_menu.addAction(
            ("✓  " if self._cfg.show_filmstrip else "    ") + "底部胶片缩略图 (T)",
            self.toggle_filmstrip,
        )
        panel_menu.addAction(
            ("✓  " if self._info_panel_open else "    ") + "媒体信息与直方图 (I)",
            self.toggle_info_panel,
        )
        panel_menu.addAction("幻灯片播放 (S)", self.toggle_slideshow)

        if has_img and self._current_path:
            menu.addSeparator()
            menu.addAction("移至回收站 (Delete)", self.delete_current_image)

        menu.addSeparator()
        sys_menu = menu.addMenu("系统与更新")
        sys_menu.addAction("关联图片格式 / 设为系统默认…", self.open_association_dialog)
        sys_menu.addAction("检查软件更新…", lambda: self.check_for_updates(manual=True))
        menu.addAction("偏好设置 (,)", self.open_settings)
        return menu

    def _show_canvas_context_menu(self, global_pos: QPoint) -> None:
        self._last_context_canvas_pos = QPointF(self.canvas.mapFromGlobal(global_pos))
        menu = self._build_canvas_context_menu()
        menu.exec(global_pos)

    # ------------------------------------------------------------------
    # Keyboard Shortcuts
    # ------------------------------------------------------------------
    def keyPressEvent(self, event: QKeyEvent) -> None:
        key = event.key()
        mods = event.modifiers()
        ctrl = bool(mods & Qt.KeyboardModifier.ControlModifier)
        shift = bool(mods & Qt.KeyboardModifier.ShiftModifier)

        if self._is_gallery_visible() and self.gallery.edit_search.hasFocus():
            if key == Qt.Key.Key_Escape:
                self.gallery.edit_search.clearFocus()
                self.toggle_gallery(False)
            else:
                super().keyPressEvent(event)
            return

        if self._is_crop_visible():
            if isinstance(QApplication.focusWidget(), QLineEdit):
                if key == Qt.Key.Key_Escape:
                    QApplication.focusWidget().clearFocus()
                    self._cancel_crop()
                else:
                    super().keyPressEvent(event)
                return
            if key in (Qt.Key.Key_Escape, Qt.Key.Key_C):
                self._cancel_crop()
                return
            if key in (Qt.Key.Key_Return, Qt.Key.Key_Enter):
                self._apply_crop()
                return
            step = 10 if shift else 1
            if key == Qt.Key.Key_Left:
                self.canvas.nudge_crop(-step, 0)
                return
            if key == Qt.Key.Key_Right:
                self.canvas.nudge_crop(step, 0)
                return
            if key == Qt.Key.Key_Up:
                self.canvas.nudge_crop(0, -step)
                return
            if key == Qt.Key.Key_Down:
                self.canvas.nudge_crop(0, step)
                return

        if self._is_compare_visible():
            if key in (Qt.Key.Key_Escape, Qt.Key.Key_B):
                self.exit_compare()
                return
            if key == Qt.Key.Key_Space and self._compare_view is not None:
                self._compare_view.toggle_play()
                return
            if key == Qt.Key.Key_BracketLeft and self._compare_view is not None:
                self._compare_view.step_frames(-1)
                return
            if key == Qt.Key.Key_BracketRight and self._compare_view is not None:
                self._compare_view.step_frames(1)
                return
            if key == Qt.Key.Key_X and self._compare_view is not None:
                self._compare_view.swap_slots()
                return
            super().keyPressEvent(event)
            return

        if key == Qt.Key.Key_Escape:
            if self.canvas.selected_ocr_text():
                self.canvas.clear_ocr_selection()
            elif self._is_fullscreen:
                self.toggle_fullscreen()
            elif self._is_ocr_visible():
                self.ocr_panel._close()
            elif self._is_gallery_visible():
                self.toggle_gallery(False)
            else:
                self.close()
            return

        if ctrl and key == Qt.Key.Key_A:
            if self.canvas.select_all_ocr_text():
                self.show_toast("已全选图中文字")
            return
        if ctrl and shift and key == Qt.Key.Key_O:
            self.open_folder_dialog()
        elif ctrl and key == Qt.Key.Key_O:
            self.open_file_dialog()
        elif ctrl and shift and key == Qt.Key.Key_S:
            self.open_batch_convert_dialog()
        elif ctrl and key == Qt.Key.Key_S:
            self.export_current_image()
        elif ctrl and key == Qt.Key.Key_Z:
            self.undo_edit()
        elif ctrl and key == Qt.Key.Key_C:
            sel_txt = self.canvas.selected_ocr_text()
            if sel_txt:
                QGuiApplication.clipboard().setText(sel_txt)
                self.show_toast("已复制选中文字")
            else:
                self.copy_image_to_clipboard()
        elif ctrl and shift and key == Qt.Key.Key_V:
            self.pin_from_clipboard_global()
        elif ctrl and key == Qt.Key.Key_V:
            self.paste_from_clipboard()
        elif ctrl and key == Qt.Key.Key_T:
            self.toggle_always_on_top()
        elif ctrl and key == Qt.Key.Key_N:
            self.spawn_new_window.emit("")
        elif key == Qt.Key.Key_Tab:
            self.toggle_temp_bar_pin()
        elif key == Qt.Key.Key_C:
            self.toggle_crop_mode()
        elif shift and key == Qt.Key.Key_Left and (self._active_video_path or self._live_video_path):
            self.step_video_seconds(-1.0)
        elif shift and key == Qt.Key.Key_Right and (self._active_video_path or self._live_video_path):
            self.step_video_seconds(1.0)
        elif key in (Qt.Key.Key_Left, Qt.Key.Key_A, Qt.Key.Key_PageUp):
            self.prev_image()
        elif key in (Qt.Key.Key_Right, Qt.Key.Key_D, Qt.Key.Key_PageDown):
            self.next_image()
        elif key == Qt.Key.Key_Home:
            self.goto_index(0)
        elif key == Qt.Key.Key_End and self._image_list:
            self.goto_index(len(self._image_list) - 1)
        elif key in (Qt.Key.Key_Up, Qt.Key.Key_Plus, Qt.Key.Key_Equal):
            self.canvas.zoom_by(1.22)
        elif key in (Qt.Key.Key_Down, Qt.Key.Key_Minus):
            self.canvas.zoom_by(1 / 1.22)
        elif key == Qt.Key.Key_1:
            self.canvas.set_actual_size()
            self.show_toast("实际大小 100%", 800)
        elif key == Qt.Key.Key_0:
            self.canvas.fit_to_window()
            self.show_toast("适应窗口", 800)
        elif key == Qt.Key.Key_R:
            self._rotate_cw()
        elif key == Qt.Key.Key_L:
            self._rotate_ccw()
        elif key == Qt.Key.Key_H:
            self._flip_h()
        elif key == Qt.Key.Key_V:
            self._flip_v()
        elif key == Qt.Key.Key_P:
            self.pin_current_image()
        elif key == Qt.Key.Key_O:
            self.trigger_ocr()
        elif key == Qt.Key.Key_I:
            self.toggle_info_panel()
        elif key == Qt.Key.Key_T:
            self.toggle_filmstrip()
        elif key == Qt.Key.Key_G:
            self.toggle_gallery()
        elif key == Qt.Key.Key_B:
            self.toggle_compare()
        elif key == Qt.Key.Key_S:
            self.toggle_slideshow()
        elif key in (Qt.Key.Key_F, Qt.Key.Key_F11, Qt.Key.Key_Return, Qt.Key.Key_Enter):
            self.toggle_fullscreen()
        elif key == Qt.Key.Key_Space:
            if self._active_video_path or self._live_video_path:
                self.toggle_video_play()
            elif self.canvas.is_animated():
                self.canvas.toggle_anim_play()
            else:
                self.next_image()
        elif key == Qt.Key.Key_BracketLeft:
            if self._active_video_path or self._live_video_path:
                self.step_video_frames(-1)
            else:
                self.canvas.step_anim_frame(-1)
        elif key == Qt.Key.Key_BracketRight:
            if self._active_video_path or self._live_video_path:
                self.step_video_frames(1)
            else:
                self.canvas.step_anim_frame(1)
        elif key == Qt.Key.Key_Delete:
            self.delete_current_image()
        elif key == Qt.Key.Key_Comma:
            self.open_settings()
        else:
            super().keyPressEvent(event)

    def closeEvent(self, event) -> None:
        from ..core.thread_utils import retire_qthread

        self._closing = True
        self._scan_gen += 1
        self._video_gen += 1
        self._idle_timer.stop()
        self._cursor_hide_timer.stop()
        if hasattr(self, "_video_present_timer"):
            self._video_present_timer.stop()
        if hasattr(self, "_seek_throttle_timer"):
            self._seek_throttle_timer.stop()
        self._hide_floating_tooltips()
        if self._compare_view is not None:
            self._compare_view.teardown()
        for worker in [
            self._update_thread,
            self._scan_worker,
            *self._retired_scan_workers,
            self._video_compat_worker,
            *self._retired_compat_workers,
        ]:
            retire_qthread(worker, wait_ms=250)
        self._update_thread = None
        self._scan_worker = None
        self._retired_scan_workers.clear()
        self._video_compat_worker = None
        self._retired_compat_workers.clear()
        self._stop_video()
        if self._scrub_engine is not None:
            self._scrub_engine.shutdown()
        self._unregister_global_hotkey()
        if not self._is_fullscreen and not self.isMaximized():
            if self._compare_active and self._pre_compare_geometry is not None:
                self._cfg.window_width = self._pre_compare_geometry.width()
                self._cfg.window_height = self._pre_compare_geometry.height()
            elif not self._compare_active:
                self._cfg.window_width = self.width()
                self._cfg.window_height = self.height()
            self._cfg_mgr.save()
        self.window_closed.emit(self)
        super().closeEvent(event)
