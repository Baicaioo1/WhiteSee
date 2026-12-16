"""EXIF metadata extraction and fast RGB/Luminance histogram computation."""

from __future__ import annotations

import os
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import TYPE_CHECKING, Any

from PySide6.QtCore import Qt
from PySide6.QtGui import QImage

if TYPE_CHECKING:
    import numpy as np


@dataclass
class ImageMetadata:
    file_name: str = ""
    file_path: str = ""
    file_size_str: str = ""
    file_size_bytes: int = 0
    format_name: str = ""
    dimensions: str = ""
    megapixels: str = ""
    color_mode: str = ""
    modified_time: str = ""

    # Camera / EXIF
    camera_make: str = ""
    camera_model: str = ""
    lens_model: str = ""
    date_taken: str = ""
    focal_length: str = ""
    aperture: str = ""
    shutter_speed: str = ""
    iso: str = ""
    exposure_bias: str = ""
    flash: str = ""
    metering_mode: str = ""
    white_balance: str = ""
    color_space: str = ""
    software: str = ""
    gps_coords: str = ""

    extra: dict[str, str] = field(default_factory=dict)

    def has_exif(self) -> bool:
        return any(
            [
                self.camera_model,
                self.camera_make,
                self.lens_model,
                self.focal_length,
                self.aperture,
                self.shutter_speed,
                self.iso,
                self.date_taken,
            ]
        )


def format_file_size(num_bytes: int) -> str:
    if num_bytes < 1024:
        return f"{num_bytes} B"
    for unit in ("KB", "MB", "GB"):
        num_bytes_f = num_bytes / 1024.0
        if num_bytes_f < 1024.0 or unit == "GB":
            return f"{num_bytes_f:.2f} {unit}"
        num_bytes = int(num_bytes_f)
    return f"{num_bytes} B"


def _to_float(val: Any) -> float | None:
    try:
        if hasattr(val, "numerator") and hasattr(val, "denominator"):
            return float(val.numerator) / float(val.denominator) if val.denominator else None
        if isinstance(val, tuple) and len(val) == 2 and val[1]:
            return float(val[0]) / float(val[1])
        return float(val)
    except Exception:
        return None


def _format_shutter(val: Any) -> str:
    f = _to_float(val)
    if f is None or f <= 0:
        return ""
    if f >= 1.0:
        return f"{f:.1f}s" if f % 1 else f"{int(f)}s"
    denom = round(1.0 / f)
    return f"1/{denom}s"


def _format_gps(gps_info: dict[Any, Any]) -> str:
    try:
        from PIL import ExifTags

        gps_tags = {ExifTags.GPSTAGS.get(k, k): v for k, v in gps_info.items()}
        lat = gps_tags.get("GPSLatitude")
        lat_ref = gps_tags.get("GPSLatitudeRef", "N")
        lon = gps_tags.get("GPSLongitude")
        lon_ref = gps_tags.get("GPSLongitudeRef", "E")
        if not lat or not lon:
            return ""

        def _dms(dms_tuple: Any) -> float:
            d = _to_float(dms_tuple[0]) or 0.0
            m = _to_float(dms_tuple[1]) or 0.0
            s = _to_float(dms_tuple[2]) or 0.0
            return d + m / 60.0 + s / 3600.0

        lat_val = _dms(lat) * (-1 if str(lat_ref).upper() == "S" else 1)
        lon_val = _dms(lon) * (-1 if str(lon_ref).upper() == "W" else 1)
        return f"{lat_val:.5f}, {lon_val:.5f}"
    except Exception:
        return ""


_METERING_MAP = {
    1: "平均测光",
    2: "中央重点平均",
    3: "点测光",
    4: "多点测光",
    5: "评价/矩阵测光",
    6: "局部测光",
}

_COLOR_SPACE_MAP = {
    1: "sRGB",
    2: "Adobe RGB",
    65535: "未校准 / 广色域",
}


def extract_metadata(path: str | None, qimg: QImage | None = None, fmt_label: str = "") -> ImageMetadata:
    """Extract file stats + EXIF camera metadata."""
    meta = ImageMetadata()

    if qimg is not None and not qimg.isNull():
        w, h = qimg.width(), qimg.height()
        meta.dimensions = f"{w} × {h} px"
        mp = (w * h) / 1_000_000.0
        meta.megapixels = f"{mp:.2f} MP" if mp >= 0.1 else f"{w * h:,} px"
        meta.color_mode = "RGBA (含透明通道)" if qimg.hasAlphaChannel() else "RGB"

    if not path or not os.path.exists(path):
        meta.file_name = "剪贴板图片"
        meta.format_name = fmt_label or "MEMORY"
        return meta

    p = Path(path)
    meta.file_name = p.name
    meta.file_path = str(p)
    meta.format_name = fmt_label or p.suffix.lstrip(".").upper()

    try:
        st = p.stat()
        meta.file_size_bytes = st.st_size
        meta.file_size_str = format_file_size(st.st_size)
        meta.modified_time = datetime.fromtimestamp(st.st_mtime).strftime("%Y-%m-%d %H:%M:%S")
    except OSError:
        pass

    # Try Pillow EXIF extraction (lazy import so app startup never pays Pillow cost)
    try:
        from PIL import ExifTags, Image

        with Image.open(path) as im:
            if not meta.dimensions:
                w, h = im.size
                meta.dimensions = f"{w} × {h} px"
                meta.megapixels = f"{(w * h) / 1_000_000.0:.2f} MP"
            if im.mode:
                meta.color_mode = im.mode
            if im.format and not fmt_label:
                meta.format_name = im.format

            exif = im.getexif()
            if exif:
                base_tags = {ExifTags.TAGS.get(k, k): v for k, v in exif.items()}
                # Merge Exif SubIFD (0x8769)
                try:
                    sub_ifd = exif.get_ifd(0x8769)
                    for k, v in sub_ifd.items():
                        base_tags[ExifTags.TAGS.get(k, k)] = v
                except Exception:
                    pass
                # GPS IFD (0x8825)
                try:
                    gps_ifd = exif.get_ifd(0x8825)
                    if gps_ifd:
                        meta.gps_coords = _format_gps(gps_ifd)
                except Exception:
                    pass

                meta.camera_make = str(base_tags.get("Make", "")).strip("\x00 ")
                meta.camera_model = str(base_tags.get("Model", "")).strip("\x00 ")
                meta.lens_model = str(base_tags.get("LensModel", "")).strip("\x00 ")
                meta.software = str(base_tags.get("Software", "")).strip("\x00 ")
                meta.date_taken = str(
                    base_tags.get("DateTimeOriginal")
                    or base_tags.get("DateTimeDigitized")
                    or base_tags.get("DateTime")
                    or ""
                ).strip("\x00 ")

                fl = _to_float(base_tags.get("FocalLength"))
                fl35 = base_tags.get("FocalLengthIn35mmFilm")
                if fl is not None:
                    fl_s = f"{fl:.1f} mm" if fl % 1 else f"{int(fl)} mm"
                    if fl35:
                        fl_s += f" (等效 {fl35} mm)"
                    meta.focal_length = fl_s

                fn = _to_float(base_tags.get("FNumber"))
                if fn is not None and fn > 0:
                    meta.aperture = f"f/{fn:.1f}"

                exp = base_tags.get("ExposureTime")
                if exp is not None:
                    meta.shutter_speed = _format_shutter(exp)

                iso = base_tags.get("ISOSpeedRatings") or base_tags.get("PhotographicSensitivity")
                if iso is not None:
                    if isinstance(iso, (tuple, list)):
                        iso = iso[0]
                    meta.iso = f"ISO {iso}"

                eb = _to_float(base_tags.get("ExposureBiasValue"))
                if eb is not None:
                    meta.exposure_bias = f"{eb:+.1f} EV"

                mm = base_tags.get("MeteringMode")
                if isinstance(mm, int) and mm in _METERING_MAP:
                    meta.metering_mode = _METERING_MAP[mm]

                wb = base_tags.get("WhiteBalance")
                if wb == 0:
                    meta.white_balance = "自动"
                elif wb == 1:
                    meta.white_balance = "手动"

                cs = base_tags.get("ColorSpace")
                if isinstance(cs, int) and cs in _COLOR_SPACE_MAP:
                    meta.color_space = _COLOR_SPACE_MAP[cs]

                flash = base_tags.get("Flash")
                if isinstance(flash, int):
                    meta.flash = "闪光灯已触发" if (flash & 1) else "未闪光"
    except Exception:
        pass

    return meta


@dataclass
class HistogramData:
    red: Any
    green: Any
    blue: Any
    luma: Any


def compute_histogram(qimg: QImage) -> HistogramData | None:
    """Compute normalized 256-bin R, G, B, and Luminance histograms quickly."""
    if qimg.isNull():
        return None
    try:
        import numpy as np

        # Downsample large images to <= 640px for sub-millisecond computation
        sample = qimg
        if sample.width() > 640 or sample.height() > 640:
            sample = sample.scaled(
                640,
                640,
                Qt.AspectRatioMode.KeepAspectRatio,
                Qt.TransformationMode.FastTransformation,
            )
        rgb_img = sample.convertToFormat(QImage.Format.Format_RGB888)
        w, h = rgb_img.width(), rgb_img.height()
        bpl = rgb_img.bytesPerLine()
        ptr = rgb_img.constBits()
        arr = np.frombuffer(ptr, dtype=np.uint8)[: h * bpl].reshape((h, bpl))
        rgb = arr[:, : w * 3].reshape((h, w, 3))

        r_hist = np.bincount(rgb[:, :, 0].ravel(), minlength=256).astype(np.float32)
        g_hist = np.bincount(rgb[:, :, 1].ravel(), minlength=256).astype(np.float32)
        b_hist = np.bincount(rgb[:, :, 2].ravel(), minlength=256).astype(np.float32)
        luma = (
            0.299 * rgb[:, :, 0].astype(np.float32)
            + 0.587 * rgb[:, :, 1].astype(np.float32)
            + 0.114 * rgb[:, :, 2].astype(np.float32)
        ).astype(np.uint8)
        l_hist = np.bincount(luma.ravel(), minlength=256).astype(np.float32)

        # Normalize using 99th percentile so single pure-black/white spikes don't crush the curve
        peak = max(
            float(np.percentile(r_hist, 98.5)),
            float(np.percentile(g_hist, 98.5)),
            float(np.percentile(b_hist, 98.5)),
            float(np.percentile(l_hist, 98.5)),
            1.0,
        )
        return HistogramData(
            red=np.clip(r_hist / peak, 0.0, 1.0),
            green=np.clip(g_hist / peak, 0.0, 1.0),
            blue=np.clip(b_hist / peak, 0.0, 1.0),
            luma=np.clip(l_hist / peak, 0.0, 1.0),
        )
    except Exception:
        return None
