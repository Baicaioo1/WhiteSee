"""Video & Live Photo probing, Motion Photo extraction, frame capture, and media format conversion via PyAV."""

from __future__ import annotations

import hashlib
import os
import re
import shutil
import tempfile
import threading
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

from PySide6.QtCore import QObject, QRectF, QSize, Qt, Signal
from PySide6.QtGui import QColor, QFont, QImage, QPainter, QPainterPath, QPen, QTransform

from .crop_engine import save_exported_qimage, unique_output_path
from .folder_scanner import LIVE_STILL_EXTENSIONS, is_video_file

_MICRO_VIDEO_RE = re.compile(rb'MicroVideoOffset\s*[=>]\s*"?(\d+)"?')


@dataclass
class VideoMeta:
    width: int = 0
    height: int = 0
    duration_ms: int = 0
    fps: float = 30.0
    frame_count: int = 0
    codec: str = ""
    has_audio: bool = False


def _stream_rotation(stream) -> int:
    """Best-effort detection of stream rotation degrees (0/90/180/270)."""
    try:
        rot = stream.metadata.get("rotate")
        if rot is not None:
            deg = int(round(float(rot))) % 360
            if deg in (90, 180, 270):
                return deg
    except Exception:
        pass
    try:
        side = getattr(stream, "side_data", None) or {}
        for k, v in side.items():
            if "DISPLAYMATRIX" in str(k).upper() and isinstance(v, (int, float)):
                deg = (-int(round(float(v)))) % 360
                if deg in (90, 180, 270):
                    return deg
    except Exception:
        pass
    return 0


def _apply_rotation_qimage(qimg: QImage, degrees: int) -> QImage:
    if degrees not in (90, 180, 270) or qimg.isNull():
        return qimg
    return qimg.transformed(QTransform().rotate(degrees), Qt.TransformationMode.SmoothTransformation)


def _format_duration_text(ms: int) -> str:
    sec = max(0.0, ms / 1000.0)
    m = int(sec // 60)
    s = sec % 60.0
    return f"{m:02d}:{s:05.2f}"


def _prune_temp_cache(cache_dir: Path, max_bytes: int = 512 * 1024 * 1024) -> None:
    """Evict oldest cached artifacts so temp dirs stay bounded below `max_bytes`."""
    try:
        entries: list[tuple[float, int, Path]] = []
        total = 0
        for p in cache_dir.iterdir():
            if not p.is_file() or p.name.endswith((".tmp", ".tmp.mp4")):
                continue
            try:
                st = p.stat()
            except OSError:
                continue
            total += st.st_size
            entries.append((st.st_mtime, st.st_size, p))
        if total <= max_bytes:
            return
        entries.sort(key=lambda item: item[0])
        for _mtime, sz, p in entries:
            if total <= max_bytes:
                break
            try:
                p.unlink(missing_ok=True)
                total -= sz
            except OSError:
                pass
    except OSError:
        pass


_MP4_SIGNATURES = (b"ftypmp42", b"ftypisom", b"ftypmp41", b"ftypqt  ", b"ftypM4V ")


def find_live_photo_video(image_path: str) -> str | None:
    """Detect companion video for Apple Live Photos (<stem>.mov) or Android/Pixel Motion Photos."""
    if not image_path or not os.path.exists(image_path):
        return None
    p = Path(image_path)
    ext = p.suffix.lower()
    if ext not in LIVE_STILL_EXTENSIONS:
        return None

    # 1. Apple Live Photo pair: direct sibling probe first before falling back to directory scan
    for mov_ext in (".mov", ".MOV"):
        cand = p.with_suffix(mov_ext)
        if cand.is_file():
            return os.path.normpath(str(cand))
    stem_low = p.stem.lower()
    try:
        with os.scandir(p.parent) as it:
            for entry in it:
                if not entry.is_file():
                    continue
                name, e_ext = os.path.splitext(entry.name)
                if e_ext.lower() == ".mov" and name.lower() == stem_low:
                    return os.path.normpath(entry.path)
    except OSError:
        pass

    # 2. Android / Google Motion Photo: bounded streaming extraction after JPEG EOI
    if ext in (".jpg", ".jpeg"):
        try:
            st = os.stat(image_path)
            fsize = st.st_size
            if fsize < 8192 or fsize > 48 * 1024 * 1024:
                return None

            cache_dir = Path(tempfile.gettempdir()) / "WhiteSeeMotion"
            cache_dir.mkdir(parents=True, exist_ok=True)
            digest = hashlib.sha1(f"{os.path.normpath(image_path)}|{fsize}|{st.st_mtime_ns}".encode()).hexdigest()[:16]
            cached_mp4 = cache_dir / f"{digest}.mp4"
            if cached_mp4.exists() and cached_mp4.stat().st_size > 4096:
                return str(cached_mp4)

            mp4_start = -1
            with open(image_path, "rb") as fp:
                head = fp.read(512_000)
                m = _MICRO_VIDEO_RE.search(head)
                if m:
                    offset = int(m.group(1))
                    cand = fsize - offset
                    if 4096 < cand < fsize - 16:
                        fp.seek(cand + 4)
                        if fp.read(4) == b"ftyp":
                            mp4_start = cand

                if mp4_start < 0:
                    fp.seek(0)
                    pos = 0
                    seen_eoi = False
                    tail = b""
                    chunk_sz = 4 * 1024 * 1024
                    while pos < fsize:
                        chunk = fp.read(chunk_sz)
                        if not chunk:
                            break
                        buf = tail + chunk
                        buf_start = pos - len(tail)
                        search_from = 0
                        if not seen_eoi:
                            eoi = buf.find(b"\xff\xd9")
                            if eoi >= 0:
                                seen_eoi = True
                                search_from = eoi + 2
                        if seen_eoi and search_from < len(buf):
                            for sig in _MP4_SIGNATURES:
                                hit = buf.find(sig, search_from)
                                if hit >= 4:
                                    box_sz = int.from_bytes(buf[hit - 4 : hit], "big")
                                    if 8 <= box_sz <= 64:
                                        mp4_start = buf_start + hit - 4
                                        break
                        if mp4_start >= 0:
                            break
                        pos += len(chunk)
                        tail = buf[-16:] if len(buf) > 16 else buf

                if mp4_start > 0 and fsize - mp4_start > 4096:
                    tmp = cache_dir / f"{digest}.{threading.get_ident()}.tmp"
                    try:
                        fp.seek(mp4_start)
                        with open(tmp, "wb") as out:
                            while True:
                                slice_buf = fp.read(1024 * 1024)
                                if not slice_buf:
                                    break
                                out.write(slice_buf)
                        os.replace(tmp, cached_mp4)
                        _prune_temp_cache(cache_dir)
                        return str(cached_mp4)
                    except OSError:
                        tmp.unlink(missing_ok=True)
        except Exception:
            pass
    return None


def _meta_from_container(container) -> tuple[VideoMeta, object | None, int]:
    """Extract VideoMeta, primary video stream, and rotation from an already open PyAV container."""
    meta = VideoMeta()
    vstreams = container.streams.video
    if not vstreams:
        return meta, None, 0
    vs = vstreams[0]
    rot = _stream_rotation(vs)
    w = int(vs.width or vs.codec_context.width or 0)
    h = int(vs.height or vs.codec_context.height or 0)
    if rot in (90, 270):
        w, h = h, w
    rate = vs.average_rate or vs.guessed_rate
    fps = float(rate) if rate and float(rate) > 0 else 30.0
    fps = max(1.0, min(240.0, fps))

    dur_ms = 0
    if vs.duration is not None and vs.time_base is not None:
        dur_ms = int(round(float(vs.duration * vs.time_base) * 1000.0))
    elif container.duration is not None:
        dur_ms = int(round(container.duration / 1000.0))
    dur_ms = max(0, dur_ms)

    frames = int(vs.frames or 0)
    if frames <= 0 and dur_ms > 0:
        frames = max(1, int(round((dur_ms / 1000.0) * fps)))

    meta.width = w
    meta.height = h
    meta.duration_ms = dur_ms
    meta.fps = fps
    meta.frame_count = max(1, frames)
    meta.codec = str(vs.codec_context.name or "video").upper()
    meta.has_audio = len(container.streams.audio) > 0
    return meta, vs, rot


def probe_video(path: str) -> VideoMeta:
    """Inspect video container dimensions, fps, duration, frame count, codec, and audio presence."""
    try:
        import av

        with av.open(path) as container:
            meta, _vs, _rot = _meta_from_container(container)
            return meta
    except Exception:
        return VideoMeta()


def probe_and_first_frame(path: str) -> tuple[VideoMeta, QImage]:
    """Open video container ONCE to inspect metadata and decode the initial poster frame."""
    if not path or not os.path.exists(path):
        return VideoMeta(), QImage()
    try:
        import av

        with av.open(path) as container:
            meta, vs, rot = _meta_from_container(container)
            if vs is None:
                return meta, QImage()
            vs.thread_count = 2
            for frame in container.decode(video=0):
                return meta, _reformat_av_frame_to_qimage(frame, max_dim=1920, rotation=rot, interp="BILINEAR")
            return meta, QImage()
    except Exception:
        return VideoMeta(), QImage()


def format_video_info_rows(vmeta: VideoMeta, is_live: bool = False) -> list[tuple[str, str]]:
    """Build key/value summary rows for InfoPanel."""
    rows: list[tuple[str, str]] = []
    if is_live:
        rows.append(("媒体类型", "实况照片 (Live Photo)"))
    if vmeta.duration_ms > 0:
        rows.append(("时长", _format_duration_text(vmeta.duration_ms)))
    if vmeta.fps > 0:
        rows.append(("帧率", f"{vmeta.fps:.2f} fps"))
    if vmeta.frame_count > 0:
        rows.append(("总帧数", f"{vmeta.frame_count} 帧"))
    if vmeta.codec:
        rows.append(("视频编码", f"{vmeta.codec}" + (" · 含音频" if vmeta.has_audio else " · 无音频")))
    return rows


def _reformat_av_frame_to_qimage(
    frame, max_dim: int = 0, rotation: int = 0, interp: str = "BICUBIC"
) -> QImage:
    """Convert PyAV VideoFrame to an independent RGB QImage, using C-level libswscale downscaling when requested."""
    import numpy as np

    fw = int(getattr(frame, "width", 0) or 0)
    fh = int(getattr(frame, "height", 0) or 0)
    if max_dim > 0 and fw > 0 and fh > 0 and max(fw, fh) > max_dim:
        scale = max_dim / max(fw, fh)
        tw = max(2, int(round(fw * scale)) & ~1)
        th = max(2, int(round(fh * scale)) & ~1)
        try:
            rf = frame.reformat(width=tw, height=th, format="rgb24", interpolation=interp)
        except (TypeError, ValueError):
            rf = frame.reformat(width=tw, height=th, format="rgb24")
    else:
        rf = frame.to_rgb()
    rgb = rf.to_ndarray()
    if not rgb.flags.c_contiguous:
        rgb = np.ascontiguousarray(rgb)
    h, w, ch = rgb.shape
    qimg = QImage(rgb.data, w, h, int(rgb.strides[0]), QImage.Format.Format_RGB888).copy()
    return _apply_rotation_qimage(qimg, rotation)


def _av_frame_to_qimage(frame, rotation: int = 0) -> QImage:
    return _reformat_av_frame_to_qimage(frame, max_dim=0, rotation=rotation)


def extract_video_frame(path: str, time_ms: int = 0, max_dim: int = 0) -> QImage:
    """Decode the closest frame at/near `time_ms` from a video file into an oriented QImage."""
    if not path or not os.path.exists(path):
        return QImage()
    try:
        import av

        with av.open(path) as container:
            if not container.streams.video:
                return QImage()
            vs = container.streams.video[0]
            vs.thread_type = "AUTO"
            rot = _stream_rotation(vs)
            target_sec = max(0.0, time_ms / 1000.0)
            if time_ms > 0 and vs.time_base is not None:
                pts = int(round(target_sec / float(vs.time_base)))
                try:
                    container.seek(pts, any_frame=False, backward=True, stream=vs)
                except Exception:
                    pass

            best_frame = None
            for idx, frame in enumerate(container.decode(video=0)):
                best_frame = frame
                if time_ms <= 0:
                    break
                f_sec = float(frame.pts * vs.time_base) if frame.pts is not None and vs.time_base is not None else target_sec
                if f_sec >= target_sec - 0.015 or idx >= 90:
                    break

            if best_frame is None:
                return QImage()
            return _reformat_av_frame_to_qimage(best_frame, max_dim=max_dim, rotation=rot)
    except Exception:
        return QImage()


def generate_video_thumbnail(path: str, max_size: int = 180) -> QImage:
    """Extract a thumbnail frame from video via C-level downscaling and stamp a crisp vector play badge."""
    if not path or not os.path.exists(path):
        return QImage()
    qimg = QImage()
    dur_ms = 0
    try:
        import av

        with av.open(path) as container:
            meta, vs, rot = _meta_from_container(container)
            if vs is None:
                return QImage()
            vs.thread_type = "AUTO"
            dur_ms = meta.duration_ms
            if dur_ms > 2500 and vs.time_base is not None:
                seek_sec = min(1.0, (dur_ms / 1000.0) * 0.1)
                try:
                    container.seek(int(round(seek_sec / float(vs.time_base))), any_frame=False, backward=True, stream=vs)
                except Exception:
                    pass
            target_dim = max(180, int(max_size) * 2)
            first_frame = None
            for frame in container.decode(video=0):
                first_frame = frame
                break
            if first_frame is None and dur_ms > 2500 and vs.time_base is not None:
                try:
                    container.seek(0, any_frame=False, backward=True, stream=vs)
                    for frame in container.decode(video=0):
                        first_frame = frame
                        break
                except Exception:
                    pass
            if first_frame is not None:
                qimg = _reformat_av_frame_to_qimage(first_frame, max_dim=target_dim, rotation=rot)
    except Exception:
        qimg = QImage()

    if qimg.isNull():
        return QImage()
    scaled = qimg.scaled(
        QSize(max(1, max_size), max(1, max_size)),
        Qt.AspectRatioMode.KeepAspectRatio,
        Qt.TransformationMode.SmoothTransformation,
    )
    if scaled.isNull():
        return QImage()
    out = scaled.convertToFormat(QImage.Format.Format_ARGB32_Premultiplied)
    s = min(out.width(), out.height())
    badge = max(20, min(34, int(s * 0.28)))
    if badge >= 18:
        p = QPainter(out)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.TextAntialiasing, True)
        bx = float(out.width() - badge - 6)
        by = float(out.height() - badge - 6)
        p.setPen(QPen(QColor(255, 255, 255, 72), 1.0))
        p.setBrush(QColor(12, 13, 18, 196))
        p.drawEllipse(QRectF(bx, by, float(badge), float(badge)))

        cx = bx + badge * 0.5
        cy = by + badge * 0.5
        r = badge * 0.26
        tri = QPainterPath()
        tri.moveTo(cx - r * 0.52, cy - r * 0.88)
        tri.lineTo(cx + r * 0.96, cy)
        tri.lineTo(cx - r * 0.52, cy + r * 0.88)
        tri.closeSubpath()
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor(255, 255, 255, 245))
        p.drawPath(tri)

        if dur_ms > 0 and out.width() >= 76:
            total_s = max(1, int(round(dur_ms / 1000.0)))
            m, sec = divmod(total_s, 60)
            dur_txt = f"{m}:{sec:02d}"
            font = QFont("Consolas", 8)
            font.setBold(True)
            p.setFont(font)
            fm = p.fontMetrics()
            tw = fm.horizontalAdvance(dur_txt) + 10
            th = fm.height() + 3
            pill_y = out.height() - th - 6.0
            pill_x = 6.0
            if pill_x + tw < bx - 3.0:
                pill_rect = QRectF(pill_x, pill_y, float(tw), float(th))
                p.setPen(QPen(QColor(255, 255, 255, 40), 1.0))
                p.setBrush(QColor(12, 13, 18, 196))
                p.drawRoundedRect(pill_rect, th / 2.0, th / 2.0)
                p.setPen(QColor(248, 250, 252))
                p.drawText(pill_rect, Qt.AlignmentFlag.AlignCenter, dur_txt)
        p.end()
    return out


class VideoScrubEngine(QObject):
    """Background 16-slot progressive filmstrip & latest-target chase-seek preview decoder."""

    FILMSTRIP_SLOTS = 16
    CACHE_BUCKETS = 72

    filmstrip_slot_ready = Signal(int, int, QImage)  # gen, slot_idx, qimg
    preview_ready = Signal(int, int, QImage)          # gen, time_ms, qimg
    paused_frame_ready = Signal(int, int, QImage)     # gen, time_ms, qimg

    def __init__(self, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._lock = threading.Lock()
        self._cond = threading.Condition(self._lock)
        self._gen = 0
        self._path = ""
        self._duration_ms = 0
        self._preview_cache: dict[int, QImage] = {}
        self._target: tuple[int, str, int, int, int, bool] | None = None
        self._alive = True
        self._container_idle = threading.Event()
        self._container_idle.set()
        self._filmstrip_threads: list[threading.Thread] = []
        self._worker = threading.Thread(target=self._preview_loop, name="WhiteSeeScrubWorker", daemon=True)
        self._worker.start()

    def current_generation(self) -> int:
        with self._lock:
            return self._gen

    def start_video(self, path: str, duration_ms: int) -> int:
        norm = os.path.normpath(path) if path else ""
        with self._lock:
            self._gen += 1
            gen = self._gen
            self._path = norm
            self._duration_ms = max(0, int(duration_ms))
            self._preview_cache.clear()
            self._target = None
            self._cond.notify_all()
        if norm and self._duration_ms > 0:
            t = threading.Thread(
                target=self._run_filmstrip,
                args=(gen, norm, self._duration_ms),
                name=f"WhiteSeeFilmstrip-{gen}",
                daemon=True,
            )
            with self._lock:
                self._filmstrip_threads = [th for th in self._filmstrip_threads if th.is_alive()]
                self._filmstrip_threads.append(t)
            t.start()
        return gen

    def request_preview(self, time_ms: int, duration_ms: int, paused_canvas: bool = False) -> QImage | None:
        dur = max(1, int(duration_ms))
        t_ms = max(0, min(dur, int(time_ms)))
        bucket = max(0, min(self.CACHE_BUCKETS, int(round((t_ms / dur) * self.CACHE_BUCKETS))))
        with self._lock:
            if not self._path:
                return None
            cached = self._preview_cache.get(bucket)
            if cached is not None and not paused_canvas:
                return cached
            self._target = (self._gen, self._path, t_ms, dur, bucket, bool(paused_canvas))
            self._cond.notify_all()
            return cached

    def stop(self) -> None:
        with self._lock:
            self._gen += 1
            self._path = ""
            self._duration_ms = 0
            self._target = None
            self._preview_cache.clear()
            self._cond.notify_all()

    def release_file(self, wait_ms: int = 400) -> None:
        self.stop()
        self._container_idle.wait(timeout=max(0.05, wait_ms / 1000.0))

    def shutdown(self) -> None:
        with self._lock:
            self._alive = False
            self._gen += 1
            self._path = ""
            self._target = None
            self._cond.notify_all()
        self._worker.join(timeout=0.35)
        with self._lock:
            threads = list(self._filmstrip_threads)
            self._filmstrip_threads.clear()
        for ft in threads:
            if ft.is_alive():
                ft.join(timeout=0.35)

    def _run_filmstrip(self, gen: int, path: str, duration_ms: int) -> None:
        # Yield briefly so initial QMediaPlayer buffering & UI presentation start smoothly without CPU/GIL contention
        for _ in range(7):
            time.sleep(0.04)
            with self._lock:
                if not self._alive or self._gen != gen:
                    return
        try:
            import av

            with av.open(path) as container:
                if not container.streams.video:
                    return
                vs = container.streams.video[0]
                vs.thread_count = 2
                rot = _stream_rotation(vs)
                dur_sec = max(0.05, duration_ms / 1000.0)

                for i in range(self.FILMSTRIP_SLOTS):
                    with self._lock:
                        if not self._alive or self._gen != gen:
                            return
                    t_sec = dur_sec * ((i + 0.5) / float(self.FILMSTRIP_SLOTS))
                    if vs.time_base is not None and t_sec > 0.0:
                        try:
                            container.seek(int(round(t_sec / float(vs.time_base))), any_frame=False, backward=True, stream=vs)
                        except Exception:
                            pass

                    best_frame = None
                    for frame in container.decode(video=0):
                        best_frame = frame
                        break

                    if best_frame is not None:
                        qimg = _reformat_av_frame_to_qimage(best_frame, max_dim=360, rotation=rot, interp="BILINEAR")
                        if not qimg.isNull():
                            try:
                                self.filmstrip_slot_ready.emit(gen, i, qimg)
                            except RuntimeError:
                                return
                    time.sleep(0.02)
        except Exception:
            return

    def _preview_loop(self) -> None:
        container = None
        container_path = ""
        vs = None
        rot = 0

        def close_container() -> None:
            nonlocal container, container_path, vs, rot
            if container is not None:
                try:
                    container.close()
                except Exception:
                    pass
                container = None
                container_path = ""
                vs = None
                rot = 0
            self._container_idle.set()

        try:
            import av
        except Exception:
            av = None  # type: ignore

        while True:
            with self._lock:
                if not self._alive:
                    break
                if self._target is None:
                    self._cond.wait(timeout=1.2 if container is not None else None)
                    if not self._alive:
                        break
                    if self._target is None:
                        close_container()
                        continue
                req = self._target
                self._target = None

            gen, path, time_ms, dur_ms, bucket, paused_canvas = req
            with self._lock:
                cur_gen = self._gen
            if gen != cur_gen or not path or av is None or not os.path.exists(path):
                close_container()
                continue

            try:
                if container is None or container_path != path:
                    close_container()
                    container = av.open(path)
                    container_path = path
                    self._container_idle.clear()
                    if not container.streams.video:
                        close_container()
                        continue
                    vs = container.streams.video[0]
                    vs.thread_count = 2
                    rot = _stream_rotation(vs)

                target_sec = max(0.0, time_ms / 1000.0)
                dur_sec = max(0.05, dur_ms / 1000.0)
                tol = max(0.25, dur_sec * 0.008)
                if vs.time_base is not None:
                    try:
                        pts = int(round(target_sec / float(vs.time_base)))
                        container.seek(pts, any_frame=False, backward=True, stream=vs)
                    except Exception:
                        pass

                best_frame = None
                aborted = False
                for f_idx, frame in enumerate(container.decode(video=0)):
                    with self._lock:
                        if not self._alive or self._gen != gen:
                            aborted = True
                            break
                        if not paused_canvas and self._target is not None:
                            aborted = True
                            break
                    best_frame = frame
                    f_sec = (
                        float(frame.pts * vs.time_base)
                        if (frame.pts is not None and vs.time_base is not None)
                        else target_sec
                    )
                    if (f_idx == 0 and f_sec >= target_sec - tol) or f_sec >= target_sec - 0.04 or f_idx >= 18:
                        break

                if aborted or best_frame is None:
                    continue

                preview_img = _reformat_av_frame_to_qimage(best_frame, max_dim=640, rotation=rot)
                with self._lock:
                    valid = self._alive and self._gen == gen
                    if valid and not preview_img.isNull():
                        self._preview_cache[bucket] = preview_img
                if valid and not preview_img.isNull():
                    try:
                        self.preview_ready.emit(gen, time_ms, preview_img)
                    except RuntimeError:
                        pass

                if paused_canvas and valid:
                    canvas_img = _reformat_av_frame_to_qimage(best_frame, max_dim=1920, rotation=rot)
                    with self._lock:
                        still_valid = self._alive and self._gen == gen
                    if still_valid and not canvas_img.isNull():
                        try:
                            self.paused_frame_ready.emit(gen, time_ms, canvas_img)
                        except RuntimeError:
                            pass
            except Exception:
                close_container()

        close_container()


def _qimage_to_rgb_ndarray(qimg: QImage):
    import numpy as np

    rgb = qimg.convertToFormat(QImage.Format.Format_RGB888)
    w, h = rgb.width(), rgb.height()
    bpl = rgb.bytesPerLine()
    raw = np.frombuffer(rgb.constBits(), dtype=np.uint8).reshape((h, bpl))
    return np.ascontiguousarray(raw[:, : w * 3].reshape((h, w, 3)))


def _scaled_even_dimensions(w: int, h: int, max_edge: int) -> tuple[int, int]:
    if max_edge > 0 and max(w, h) > max_edge:
        ratio = max_edge / float(max(w, h))
        w = max(2, int(round(w * ratio)))
        h = max(2, int(round(h * ratio)))
    return max(2, w - (w % 2)), max(2, h - (h % 2))


def _image_to_video(qimg: QImage, dst_path: Path, fmt: str, duration_sec: float, max_edge: int, progress_cb=None) -> tuple[bool, str]:
    import av

    tw, th = _scaled_even_dimensions(qimg.width(), qimg.height(), max_edge)
    if tw != qimg.width() or th != qimg.height():
        qimg = qimg.scaled(tw, th, Qt.AspectRatioMode.IgnoreAspectRatio, Qt.TransformationMode.SmoothTransformation)
    arr = _qimage_to_rgb_ndarray(qimg)
    fps = 24
    total_frames = max(1, int(round(max(0.5, min(30.0, duration_sec)) * fps)))
    dst_path.parent.mkdir(parents=True, exist_ok=True)
    with av.open(str(dst_path), mode="w", format=fmt) as out:
        codec = "libx264" if "libx264" in av.codecs_available else "mpeg4"
        stream = out.add_stream(codec, rate=fps)
        stream.width = tw
        stream.height = th
        stream.pix_fmt = "yuv420p"
        src_frame = av.VideoFrame.from_ndarray(arr, format="rgb24").reformat(width=tw, height=th, format="yuv420p")
        for idx in range(total_frames):
            f = src_frame.reformat(format="yuv420p")
            f.pts = idx
            for pkt in stream.encode(f):
                out.mux(pkt)
            if progress_cb and idx % 6 == 0:
                progress_cb(int((idx + 1) * 100 / total_frames))
        for pkt in stream.encode():
            out.mux(pkt)
    if progress_cb:
        progress_cb(100)
    return True, os.path.normpath(str(dst_path))


def _video_to_animated_image(
    video_path: str,
    dst_path: Path,
    fmt: str,
    fps: int = 12,
    max_edge: int = 640,
    quality: int = 88,
    progress_cb=None,
) -> tuple[bool, str]:
    import av
    from PIL import Image

    vmeta = probe_video(video_path)
    src_fps = vmeta.fps or 30.0
    target_fps = max(2, min(30, int(fps)))
    step = max(1, int(round(src_fps / target_fps)))
    effective_max = max_edge if max_edge > 0 else 720
    frames_pil: list[Image.Image] = []
    max_frames = 180

    with av.open(video_path) as container:
        vs = container.streams.video[0]
        rot = _stream_rotation(vs)
        for idx, frame in enumerate(container.decode(video=0)):
            if idx % step != 0:
                continue
            arr = frame.to_rgb().to_ndarray()
            im = Image.fromarray(arr, mode="RGB")
            if rot == 90:
                im = im.rotate(-90, expand=True)
            elif rot == 180:
                im = im.rotate(180, expand=True)
            elif rot == 270:
                im = im.rotate(90, expand=True)
            if max(im.width, im.height) > effective_max:
                im.thumbnail((effective_max, effective_max), Image.Resampling.LANCZOS)
            frames_pil.append(im)
            if progress_cb:
                progress_cb(min(92, int(len(frames_pil) * 90 / max_frames)))
            if len(frames_pil) >= max_frames:
                break

    if not frames_pil:
        return False, "无法从视频读取动画帧"
    dst_path.parent.mkdir(parents=True, exist_ok=True)
    dur_ms = max(20, int(round(1000.0 / target_fps)))
    if fmt == "webp_anim":
        frames_pil[0].save(
            str(dst_path),
            format="WEBP",
            save_all=True,
            append_images=frames_pil[1:],
            duration=dur_ms,
            loop=0,
            quality=quality,
        )
    else:
        pal = [im.convert("P", palette=Image.Palette.ADAPTIVE, colors=256) for im in frames_pil]
        pal[0].save(
            str(dst_path),
            format="GIF",
            save_all=True,
            append_images=pal[1:],
            duration=dur_ms,
            loop=0,
            optimize=True,
        )
    if progress_cb:
        progress_cb(100)
    return True, os.path.normpath(str(dst_path))


def _transcode_video(
    video_path: str,
    dst_path: Path,
    fmt: str,
    max_edge: int = 0,
    progress_cb=None,
) -> tuple[bool, str]:
    import av

    dst_path.parent.mkdir(parents=True, exist_ok=True)
    with av.open(video_path) as in_c:
        in_v = in_c.streams.video[0]
        rot = _stream_rotation(in_v)
        src_w = int(in_v.width or in_v.codec_context.width or 640)
        src_h = int(in_v.height or in_v.codec_context.height or 480)
        if rot in (90, 270):
            src_w, src_h = src_h, src_w
        out_w, out_h = _scaled_even_dimensions(src_w, src_h, max_edge)
        fps = float(in_v.average_rate or in_v.guessed_rate or 30.0)
        fps = max(1.0, min(120.0, fps))
        est_frames = max(1, int(in_v.frames or 0) or int(round((probe_video(video_path).duration_ms / 1000.0) * fps)))

        in_a = in_c.streams.audio[0] if in_c.streams.audio else None
        out_fmt = "mov" if fmt == "mov" else "mp4"
        with av.open(str(dst_path), mode="w", format=out_fmt) as out_c:
            codec = "libx264" if "libx264" in av.codecs_available else "mpeg4"
            out_v = out_c.add_stream(codec, rate=round(fps))
            out_v.width = out_w
            out_v.height = out_h
            out_v.pix_fmt = "yuv420p"
            if codec == "libx264":
                out_v.options = {"preset": "veryfast", "crf": "20"}

            out_a = None
            resampler = None
            if in_a is not None:
                try:
                    sr = int(in_a.rate or 44100)
                    out_a = out_c.add_stream("aac", rate=sr)
                    resampler = av.AudioResampler(format="fltp", layout="stereo", rate=sr)
                except Exception:
                    out_a = None
                    resampler = None

            v_idx = 0
            streams_to_decode = [in_v] + ([in_a] if out_a is not None else [])
            for pkt in in_c.demux(streams_to_decode):
                for frame in pkt.decode():
                    if pkt.stream.type == "video":
                        vf = frame
                        if rot in (90, 180, 270):
                            from PIL import Image
                            import numpy as np

                            im = Image.fromarray(vf.to_rgb().to_ndarray(), mode="RGB")
                            if rot == 90:
                                im = im.rotate(-90, expand=True)
                            elif rot == 180:
                                im = im.rotate(180, expand=True)
                            elif rot == 270:
                                im = im.rotate(90, expand=True)
                            if (im.width, im.height) != (out_w, out_h):
                                im = im.resize((out_w, out_h), Image.Resampling.LANCZOS)
                            vf = av.VideoFrame.from_ndarray(np.asarray(im), format="rgb24").reformat(
                                width=out_w, height=out_h, format="yuv420p"
                            )
                        else:
                            vf = vf.reformat(width=out_w, height=out_h, format="yuv420p")
                        vf.pts = None
                        for ep in out_v.encode(vf):
                            out_c.mux(ep)
                        v_idx += 1
                        if progress_cb and v_idx % 8 == 0:
                            progress_cb(min(96, int(v_idx * 96 / max(1, est_frames))))
                    elif pkt.stream.type == "audio" and out_a is not None and resampler is not None:
                        for af in resampler.resample(frame):
                            af.pts = None
                            for ep in out_a.encode(af):
                                out_c.mux(ep)

            for ep in out_v.encode():
                out_c.mux(ep)
            if out_a is not None:
                try:
                    for ep in out_a.encode():
                        out_c.mux(ep)
                except Exception:
                    pass
    if progress_cb:
        progress_cb(100)
    return True, os.path.normpath(str(dst_path))


def convert_media(
    src_path: str | None,
    dst_path: str | Path,
    target_fmt: str,
    *,
    live_video_path: str | None = None,
    current_frame: QImage | None = None,
    quality: int = 92,
    max_edge: int = 0,
    fps: int = 15,
    image_duration_sec: float = 3.0,
    progress_cb: Callable[[int], None] | None = None,
) -> tuple[bool, str]:
    """Unified converter for Image, Video, and Live Photo across formats."""
    dst = Path(dst_path)
    src_is_video = bool(src_path and is_video_file(src_path))
    video_src = src_path if src_is_video else live_video_path

    try:
        # 1. Static frame/image export (png, jpg, webp, tiff, bmp, pdf)
        if target_fmt in ("png", "jpg", "jpeg", "webp", "tiff", "tif", "bmp", "pdf"):
            qimg = current_frame if (current_frame is not None and not current_frame.isNull()) else QImage()
            if qimg.isNull() and src_path:
                if src_is_video:
                    qimg = extract_video_frame(src_path, 0)
                else:
                    from .image_loader import load_image_sync

                    qimg = load_image_sync(src_path).qimage
            if progress_cb:
                progress_cb(60)
            ok, msg = save_exported_qimage(qimg, dst, fmt=target_fmt, quality=quality, max_edge=max_edge)
            if progress_cb and ok:
                progress_cb(100)
            return ok, msg

        # 2. Animated GIF / Animated WebP from video or Live Photo
        if target_fmt in ("gif", "webp_anim"):
            if not video_src:
                return False, "当前媒体不包含视频轨，无法生成动图"
            return _video_to_animated_image(
                video_src, dst, target_fmt, fps=fps, max_edge=max_edge, quality=quality, progress_cb=progress_cb
            )

        # 3. MP4 / MOV output (from Video, Live Photo, or Static Image -> Video clip)
        if target_fmt in ("mp4", "mov"):
            if video_src:
                if (
                    Path(video_src).suffix.lower() == f".{target_fmt}"
                    and max_edge == 0
                ):
                    dst.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(video_src, dst)
                    if progress_cb:
                        progress_cb(100)
                    return True, os.path.normpath(str(dst))
                return _transcode_video(video_src, dst, target_fmt, max_edge=max_edge, progress_cb=progress_cb)

            qimg = current_frame if (current_frame is not None and not current_frame.isNull()) else QImage()
            if qimg.isNull() and src_path:
                from .image_loader import load_image_sync

                qimg = load_image_sync(src_path).qimage
            if qimg.isNull():
                return False, "没有可转换的视频或图像画面"
            return _image_to_video(qimg, dst, target_fmt, image_duration_sec, max_edge, progress_cb=progress_cb)

        # 4. Export as Live Photo Pair (<stem>.jpg + <stem>.mov) or Split
        if target_fmt in ("live_pair", "live_split"):
            if not video_src:
                return False, "需要视频或实况才能导出实况照片组"
            out_dir = dst if dst.is_dir() or not dst.suffix else dst.parent
            stem = Path(src_path).stem if src_path else "WhiteSee_实况"
            cover_img = current_frame if (current_frame is not None and not current_frame.isNull()) else extract_video_frame(video_src, 0)
            if cover_img.isNull():
                return False, "无法读取实况封面画面"

            if target_fmt == "live_split":
                img_path = unique_output_path(out_dir, f"{stem}_封面", "jpg")
                vid_path = unique_output_path(out_dir, f"{stem}_动态视频", "mp4")
                ok1, msg1 = save_exported_qimage(cover_img, img_path, fmt="jpg", quality=quality, max_edge=max_edge)
                if not ok1:
                    return False, msg1
                ok2, msg2 = convert_media(
                    video_src, vid_path, "mp4", live_video_path=video_src, max_edge=max_edge, progress_cb=progress_cb
                )
                return (ok2, msg1 if ok2 else msg2)

            # live_pair: matching <stem>.jpg + <stem>.mov
            base_jpg = unique_output_path(out_dir, stem, "jpg")
            pair_stem = base_jpg.stem
            pair_mov = Path(out_dir) / f"{pair_stem}.mov"
            ok1, msg1 = save_exported_qimage(cover_img, base_jpg, fmt="jpg", quality=quality, max_edge=max_edge)
            if not ok1:
                return False, msg1
            ok2, msg2 = convert_media(
                video_src, pair_mov, "mov", live_video_path=video_src, max_edge=max_edge, progress_cb=progress_cb
            )
            return (ok2, msg1 if ok2 else msg2)

        return False, f"不支持的目标格式：{target_fmt}"
    except Exception as exc:
        return False, f"转换失败：{exc}"


_COMPAT_LOCK = threading.Lock()


def prepare_compatible_playback_mp4(path: str, force_transcode: bool = False) -> str | None:
    """Create or reuse a cached H.264/AAC MP4 copy so exotic video containers play smoothly in QMediaPlayer."""
    if not path or not os.path.exists(path):
        return None
    try:
        import av

        st = os.stat(path)
        cache_dir = Path(tempfile.gettempdir()) / "WhiteSeeTranscode"
        cache_dir.mkdir(parents=True, exist_ok=True)
        digest = hashlib.sha1(f"{os.path.normpath(path)}|{st.st_size}|{st.st_mtime_ns}".encode()).hexdigest()[:16]
        suffix = "_tc" if force_transcode else ""
        target_mp4 = cache_dir / f"{digest}{suffix}.mp4"
        if target_mp4.exists() and target_mp4.stat().st_size > 1024:
            return os.path.normpath(str(target_mp4))

        with _COMPAT_LOCK:
            if target_mp4.exists() and target_mp4.stat().st_size > 1024:
                return os.path.normpath(str(target_mp4))
            tmp_mp4 = cache_dir / f"{digest}{suffix}.{threading.get_ident()}.tmp.mp4"
            try:
                # 1. Try instant packet remux when streams are already MP4-compatible (e.g. MKV/FLV/TS with H.264+AAC).
                remuxed = False
                if not force_transcode:
                    try:
                        with av.open(path) as in_c:
                            vstreams = in_c.streams.video
                            astreams = in_c.streams.audio
                            if vstreams:
                                in_v = vstreams[0]
                                v_name = (in_v.codec_context.name or "").lower()
                                in_a = astreams[0] if astreams else None
                                a_name = (in_a.codec_context.name or "").lower() if in_a is not None else ""
                                if v_name in ("h264", "hevc") and (in_a is None or a_name in ("aac", "mp3")):
                                    with av.open(str(tmp_mp4), mode="w", format="mp4") as out_c:
                                        out_v = out_c.add_stream_from_template(in_v)
                                        out_a = out_c.add_stream_from_template(in_a) if in_a is not None else None
                                        demux_streams = [in_v] + ([in_a] if in_a is not None else [])
                                        for pkt in in_c.demux(demux_streams):
                                            if pkt.dts is None:
                                                continue
                                            pkt.stream = out_v if pkt.stream == in_v else out_a
                                            out_c.mux(pkt)
                                    remuxed = tmp_mp4.exists() and tmp_mp4.stat().st_size > 1024
                    except Exception:
                        remuxed = False
                        if tmp_mp4.exists():
                            tmp_mp4.unlink(missing_ok=True)

                if not remuxed:
                    ok, _msg = _transcode_video(path, tmp_mp4, "mp4", max_edge=0)
                    if not ok or not tmp_mp4.exists() or tmp_mp4.stat().st_size <= 1024:
                        tmp_mp4.unlink(missing_ok=True)
                        return None

                os.replace(tmp_mp4, target_mp4)
                _prune_temp_cache(cache_dir)
                return os.path.normpath(str(target_mp4))
            except Exception:
                tmp_mp4.unlink(missing_ok=True)
                return None
    except Exception:
        return None
