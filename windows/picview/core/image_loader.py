"""Multi-format image loader with lazy format plugins, LRU cache, and background preloading."""

from __future__ import annotations

import os
import threading
from collections import OrderedDict
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING

from PySide6.QtCore import QByteArray, QObject, QRunnable, QSize, Qt, QThreadPool, Signal
from PySide6.QtGui import QImage, QImageReader, QPainter, QPixmap

from .folder_scanner import (
    ANIMATED_EXTENSIONS,
    HEIF_EXTENSIONS,
    PSD_EXTENSIONS,
    RAW_EXTENSIONS,
    VECTOR_EXTENSIONS,
    VIDEO_EXTENSIONS,
)

if TYPE_CHECKING:
    from PIL import Image

_HEIF_REGISTERED = False


def _ensure_heif() -> bool:
    global _HEIF_REGISTERED
    if _HEIF_REGISTERED:
        return True
    try:
        import pillow_heif

        pillow_heif.register_heif_opener()
        _HEIF_REGISTERED = True
        return True
    except Exception:
        return False


@dataclass
class LoadedImage:
    path: str
    qimage: QImage
    original_width: int
    original_height: int
    format_label: str
    is_animated: bool = False
    frame_count: int = 1
    has_alpha: bool = False
    error: str = ""
    video_meta: object | None = None


def _pil_to_qimage(pil_img: "Image.Image") -> QImage:
    """Convert a PIL Image safely to an independent RGBA/RGB QImage."""
    if pil_img.mode not in ("RGB", "RGBA"):
        has_transparency = (
            pil_img.mode in ("RGBA", "LA", "PA")
            or ("transparency" in pil_img.info)
        )
        pil_img = pil_img.convert("RGBA" if has_transparency else "RGB")

    width, height = pil_img.size
    if pil_img.mode == "RGBA":
        data = pil_img.tobytes("raw", "RGBA")
        qimg = QImage(data, width, height, width * 4, QImage.Format.Format_RGBA8888)
        return qimg.copy()
    else:
        data = pil_img.tobytes("raw", "RGB")
        qimg = QImage(data, width, height, width * 3, QImage.Format.Format_RGB888)
        return qimg.copy()


def load_image_sync(path: str, max_svg_dim: int = 2048) -> LoadedImage:
    """Decode any supported image format into a QImage synchronously (thread-safe).

    Standard formats (JPG, PNG, WebP, GIF, BMP, TIFF, ICO) take the ultra-fast C++ QImageReader
    path first with zero third-party Python imports.
    """
    norm_path = os.path.normpath(path)
    ext = Path(norm_path).suffix.lower()
    fmt_label = ext.lstrip(".").upper() or "IMG"

    if not os.path.exists(norm_path):
        return LoadedImage(norm_path, QImage(), 0, 0, fmt_label, error="文件不存在")

    try:
        # 0. Video files (single-open metadata + poster frame decode via PyAV)
        if ext in VIDEO_EXTENSIONS:
            from .media_engine import probe_and_first_frame

            vmeta, qimg = probe_and_first_frame(norm_path)
            if qimg.isNull():
                return LoadedImage(norm_path, QImage(), 0, 0, f"VIDEO ({fmt_label})", error="无法解码视频首帧")
            return LoadedImage(
                path=norm_path,
                qimage=qimg,
                original_width=vmeta.width or qimg.width(),
                original_height=vmeta.height or qimg.height(),
                format_label=f"VIDEO ({fmt_label})",
                is_animated=False,
                frame_count=vmeta.frame_count or 1,
                has_alpha=False,
                video_meta=vmeta,
            )

        # 1. SVG / SVGZ vector rendering (lazy QSvgRenderer)
        if ext in VECTOR_EXTENSIONS:
            from PySide6.QtSvg import QSvgRenderer

            renderer = QSvgRenderer(norm_path)
            if not renderer.isValid():
                return LoadedImage(norm_path, QImage(), 0, 0, "SVG", error="无法解析 SVG 文件")
            default_size = renderer.defaultSize()
            if default_size.isEmpty():
                default_size = QSize(1024, 1024)
            target = default_size.scaled(max_svg_dim, max_svg_dim, Qt.AspectRatioMode.KeepAspectRatio)
            if target.width() < 512 and target.height() < 512:
                target = default_size.scaled(1024, 1024, Qt.AspectRatioMode.KeepAspectRatio)
            target = QSize(max(1, target.width()), max(1, target.height()))
            qimg = QImage(target, QImage.Format.Format_ARGB32_Premultiplied)
            qimg.fill(Qt.GlobalColor.transparent)
            painter = QPainter(qimg)
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
            renderer.render(painter)
            painter.end()
            return LoadedImage(
                path=norm_path,
                qimage=qimg,
                original_width=default_size.width(),
                original_height=default_size.height(),
                format_label="SVG",
                has_alpha=True,
            )

        # 2. Camera RAW formats via lazy rawpy
        if ext in RAW_EXTENSIONS:
            try:
                import rawpy
            except Exception:
                return LoadedImage(norm_path, QImage(), 0, 0, fmt_label, error="缺少 rawpy 解码组件")
            with rawpy.imread(norm_path) as raw:
                rgb = raw.postprocess(
                    use_camera_wb=True,
                    half_size=False,
                    no_auto_bright=False,
                    output_bps=8,
                )
            h, w, ch = rgb.shape
            qimg = QImage(rgb.data, w, h, w * ch, QImage.Format.Format_RGB888).copy()
            return LoadedImage(
                path=norm_path,
                qimage=qimg,
                original_width=w,
                original_height=h,
                format_label=f"RAW ({fmt_label})",
                has_alpha=False,
            )

        # 3. PSD / PSB formats via lazy psd-tools / Pillow
        if ext in PSD_EXTENSIONS:
            from PIL import Image

            pil_img = None
            try:
                from psd_tools import PSDImage

                psd = PSDImage.open(norm_path)
                pil_img = psd.composite()
            except Exception:
                pil_img = None
            if pil_img is None:
                with Image.open(norm_path) as im:
                    pil_img = im.copy()
            qimg = _pil_to_qimage(pil_img)
            return LoadedImage(
                path=norm_path,
                qimage=qimg,
                original_width=qimg.width(),
                original_height=qimg.height(),
                format_label="PSD",
                has_alpha=qimg.hasAlphaChannel(),
            )

        # 4. HEIC / HEIF / AVIF via lazy pillow-heif
        if ext in HEIF_EXTENSIONS:
            if not _ensure_heif():
                return LoadedImage(norm_path, QImage(), 0, 0, fmt_label, error="缺少 pillow-heif 解码组件")
            from PIL import Image, ImageOps

            with Image.open(norm_path) as im:
                im = ImageOps.exif_transpose(im)
                qimg = _pil_to_qimage(im)
            return LoadedImage(
                path=norm_path,
                qimage=qimg,
                original_width=qimg.width(),
                original_height=qimg.height(),
                format_label=fmt_label,
                has_alpha=qimg.hasAlphaChannel(),
            )

        # 5. Fast Qt native C++ QImageReader (handles EXIF auto-transform, JPG, PNG, WebP, GIF, BMP, TIFF, ICO...)
        reader = QImageReader(norm_path)
        reader.setAutoTransform(True)

        is_animated = False
        frame_count = 1
        if ext in ANIMATED_EXTENSIONS and reader.supportsAnimation():
            cnt = reader.imageCount()
            if cnt > 1:
                is_animated = True
                frame_count = cnt

        qimg = reader.read()
        if not qimg.isNull():
            actual_fmt = bytes(reader.format()).decode("ascii", errors="ignore").upper() or fmt_label
            return LoadedImage(
                path=norm_path,
                qimage=qimg,
                original_width=qimg.width(),
                original_height=qimg.height(),
                format_label=actual_fmt,
                is_animated=is_animated,
                frame_count=frame_count,
                has_alpha=qimg.hasAlphaChannel(),
            )

        # 6. Lazy fallback to Pillow for exotic formats (TGA, QOI, special TIFF, etc.)
        from PIL import Image, ImageOps

        with Image.open(norm_path) as im:
            im = ImageOps.exif_transpose(im)
            frames = getattr(im, "n_frames", 1)
            qimg = _pil_to_qimage(im)
            actual_fmt = (im.format or fmt_label).upper()
            return LoadedImage(
                path=norm_path,
                qimage=qimg,
                original_width=qimg.width(),
                original_height=qimg.height(),
                format_label=actual_fmt,
                is_animated=frames > 1,
                frame_count=frames,
                has_alpha=qimg.hasAlphaChannel(),
            )

    except Exception as exc:
        return LoadedImage(norm_path, QImage(), 0, 0, fmt_label, error=f"加载失败: {exc}")


def load_thumbnail_sync(path: str, size: int = 220) -> QImage:
    """Fast thumbnail loader optimized for filmstrip and gallery views."""
    norm_path = os.path.normpath(path)
    ext = Path(norm_path).suffix.lower()

    try:
        if ext in VIDEO_EXTENSIONS:
            from .media_engine import generate_video_thumbnail

            return generate_video_thumbnail(norm_path, max_size=size)

        if ext in VECTOR_EXTENSIONS:
            from PySide6.QtSvg import QSvgRenderer

            renderer = QSvgRenderer(norm_path)
            if renderer.isValid():
                d = renderer.defaultSize()
                if d.isEmpty():
                    d = QSize(size, size)
                scaled = d.scaled(size, size, Qt.AspectRatioMode.KeepAspectRatio)
                scaled = QSize(max(1, scaled.width()), max(1, scaled.height()))
                qimg = QImage(scaled, QImage.Format.Format_ARGB32_Premultiplied)
                qimg.fill(Qt.GlobalColor.transparent)
                p = QPainter(qimg)
                renderer.render(p)
                p.end()
                return qimg

        if ext in RAW_EXTENSIONS:
            import rawpy

            with rawpy.imread(norm_path) as raw:
                try:
                    thumb = raw.extract_thumb()
                    if thumb.format == rawpy.ThumbFormat.JPEG:
                        qimg = QImage.fromData(QByteArray(thumb.data))
                        if not qimg.isNull():
                            return qimg.scaled(
                                size, size,
                                Qt.AspectRatioMode.KeepAspectRatio,
                                Qt.TransformationMode.SmoothTransformation,
                            )
                except Exception:
                    pass
                rgb = raw.postprocess(use_camera_wb=True, half_size=True, output_bps=8)
                h, w, ch = rgb.shape
                qimg = QImage(rgb.data, w, h, w * ch, QImage.Format.Format_RGB888).copy()
                return qimg.scaled(
                    size, size,
                    Qt.AspectRatioMode.KeepAspectRatio,
                    Qt.TransformationMode.SmoothTransformation,
                )

        if ext in HEIF_EXTENSIONS or ext in PSD_EXTENSIONS:
            if ext in HEIF_EXTENSIONS:
                _ensure_heif()
            from PIL import Image, ImageOps

            pil_img = None
            if ext in PSD_EXTENSIONS:
                try:
                    from psd_tools import PSDImage

                    pil_img = PSDImage.open(norm_path).composite()
                except Exception:
                    pil_img = None
            if pil_img is None:
                with Image.open(norm_path) as im:
                    pil_img = ImageOps.exif_transpose(im)
                    pil_img.thumbnail((size, size), Image.Resampling.LANCZOS)
            if pil_img.width > size or pil_img.height > size:
                pil_img.thumbnail((size, size), Image.Resampling.LANCZOS)
            return _pil_to_qimage(pil_img)

        # Standard Qt fast scaled decode (reads JPEG at 1/4 or 1/8 DCT scale automatically!)
        reader = QImageReader(norm_path)
        reader.setAutoTransform(True)
        orig = reader.size()
        if orig.isValid() and (orig.width() > size or orig.height() > size):
            scaled = orig.scaled(size, size, Qt.AspectRatioMode.KeepAspectRatio)
            reader.setScaledSize(scaled)
        qimg = reader.read()
        if not qimg.isNull():
            return qimg

        from PIL import Image, ImageOps

        with Image.open(norm_path) as im:
            im = ImageOps.exif_transpose(im)
            im.thumbnail((size, size), Image.Resampling.LANCZOS)
            return _pil_to_qimage(im)
    except Exception:
        return QImage()


class _WorkerSignals(QObject):
    loaded = Signal(str, object)  # path, LoadedImage
    thumb_loaded = Signal(str, int, QImage)


class _LoadTask(QRunnable):
    def __init__(self, path: str, signals: _WorkerSignals) -> None:
        super().__init__()
        self.path = path
        self.signals = signals
        self.setAutoDelete(True)

    def run(self) -> None:
        result = load_image_sync(self.path)
        try:
            self.signals.loaded.emit(self.path, result)
        except RuntimeError:
            pass


class _ThumbTask(QRunnable):
    def __init__(self, path: str, size: int, signals: _WorkerSignals) -> None:
        super().__init__()
        self.path = path
        self.size = size
        self.signals = signals
        self.setAutoDelete(True)

    def run(self) -> None:
        qimg = load_thumbnail_sync(self.path, self.size)
        try:
            self.signals.thumb_loaded.emit(self.path, self.size, qimg)
        except RuntimeError:
            pass


class ImageCacheManager(QObject):
    """Thread-safe LRU cache with async image decoding and neighbor preloading."""

    image_ready = Signal(str, object)  # path, LoadedImage
    thumbnail_ready = Signal(str, QPixmap)

    def __init__(self, max_full_items: int = 12, max_thumb_items: int = 400) -> None:
        super().__init__()
        self._max_full = max_full_items
        self._max_thumb = max_thumb_items
        self._full_cache: OrderedDict[str, LoadedImage] = OrderedDict()
        self._thumb_cache: OrderedDict[str, QPixmap] = OrderedDict()
        self._pending_full: set[str] = set()
        self._pending_thumb: set[str] = set()
        self._lock = threading.Lock()

        self._pool = QThreadPool.globalInstance()
        self._signals = _WorkerSignals()
        self._signals.loaded.connect(self._on_full_loaded)
        self._signals.thumb_loaded.connect(self._on_thumb_loaded)

    def get_cached(self, path: str) -> LoadedImage | None:
        norm = os.path.normpath(path)
        with self._lock:
            if norm in self._full_cache:
                self._full_cache.move_to_end(norm)
                return self._full_cache[norm]
        return None

    def put_cached(self, path: str, loaded: LoadedImage) -> None:
        norm = os.path.normpath(path)
        if loaded.error or loaded.qimage.isNull():
            return
        with self._lock:
            self._full_cache[norm] = loaded
            self._full_cache.move_to_end(norm)
            while len(self._full_cache) > self._max_full:
                self._full_cache.popitem(last=False)

    def request_image(self, path: str) -> LoadedImage | None:
        """Return immediately if cached; otherwise dispatch async decode."""
        norm = os.path.normpath(path)
        cached = self.get_cached(norm)
        if cached is not None:
            return cached

        with self._lock:
            if norm not in self._pending_full:
                self._pending_full.add(norm)
                task = _LoadTask(norm, self._signals)
                self._pool.start(task, priority=5)
        return None

    def preload(self, paths: list[str]) -> None:
        """Preload neighbor images at lower priority."""
        for p in paths:
            norm = os.path.normpath(p)
            with self._lock:
                if norm in self._full_cache or norm in self._pending_full:
                    continue
                self._pending_full.add(norm)
                task = _LoadTask(norm, self._signals)
                self._pool.start(task, priority=0)

    def request_thumbnail(self, path: str, size: int = 220) -> QPixmap | None:
        norm = os.path.normpath(path)
        key = f"{norm}|{size}"
        with self._lock:
            if key in self._thumb_cache:
                self._thumb_cache.move_to_end(key)
                return self._thumb_cache[key]
            if key not in self._pending_thumb:
                self._pending_thumb.add(key)
                task = _ThumbTask(norm, size, self._signals)
                self._pool.start(task, priority=-1)
        return None

    def invalidate(self, path: str) -> None:
        norm = os.path.normpath(path)
        with self._lock:
            self._full_cache.pop(norm, None)
            keys = [k for k in self._thumb_cache if k.startswith(norm + "|")]
            for k in keys:
                self._thumb_cache.pop(k, None)

    def clear(self) -> None:
        with self._lock:
            self._full_cache.clear()
            self._thumb_cache.clear()

    def _on_full_loaded(self, path: str, result: LoadedImage) -> None:
        norm = os.path.normpath(path)
        with self._lock:
            self._pending_full.discard(norm)
            if not result.error and not result.qimage.isNull():
                self._full_cache[norm] = result
                self._full_cache.move_to_end(norm)
                while len(self._full_cache) > self._max_full:
                    self._full_cache.popitem(last=False)
        self.image_ready.emit(norm, result)

    def _on_thumb_loaded(self, path: str, size: int, qimg: QImage) -> None:
        norm = os.path.normpath(path)
        pix = QPixmap.fromImage(qimg) if not qimg.isNull() else QPixmap()
        exact_key = f"{norm}|{size}"
        with self._lock:
            self._pending_thumb.discard(exact_key)
            if not pix.isNull():
                self._thumb_cache[exact_key] = pix
                self._thumb_cache.move_to_end(exact_key)
            while len(self._thumb_cache) > self._max_thumb:
                self._thumb_cache.popitem(last=False)
        if not pix.isNull():
            self.thumbnail_ready.emit(norm, pix)
