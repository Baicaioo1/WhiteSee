"""Crop geometry, non-zero alpha transparent border trimming, and image export helpers."""

from __future__ import annotations

import os
from pathlib import Path

from PySide6.QtCore import QMarginsF, QRect, QRectF, QSize, QSizeF, Qt
from PySide6.QtGui import QImage, QPageLayout, QPageSize, QPainter, QPdfWriter

CROP_ASPECT_PRESETS: list[tuple[str, str, float | None]] = [
    ("free", "自由", None),
    ("original", "原图比例", -1.0),
    ("1:1", "1:1", 1.0),
    ("4:3", "4:3", 4.0 / 3.0),
    ("3:2", "3:2", 3.0 / 2.0),
    ("16:9", "16:9", 16.0 / 9.0),
    ("9:16", "9:16", 9.0 / 16.0),
    ("custom", "自定义", -2.0),
]


def clamp_crop_rect(rect: QRectF, img_w: int, img_h: int) -> QRectF:
    if img_w <= 0 or img_h <= 0:
        return QRectF()
    r = rect.normalized()
    w = max(1.0, min(float(img_w), round(r.width())))
    h = max(1.0, min(float(img_h), round(r.height())))
    x = max(0.0, min(float(img_w) - w, round(r.x())))
    y = max(0.0, min(float(img_h) - h, round(r.y())))
    return QRectF(x, y, w, h)


def fit_rect_to_ratio(rect: QRectF, ratio: float | None, img_w: int, img_h: int) -> QRectF:
    if not ratio or ratio <= 0 or img_w <= 0 or img_h <= 0:
        return clamp_crop_rect(rect, img_w, img_h)
    cx, cy = rect.center().x(), rect.center().y()
    w = min(rect.width(), rect.height() * ratio, float(img_w), float(img_h) * ratio)
    w = max(1.0, round(w))
    h = max(1.0, round(w / ratio))
    if h > img_h:
        h = float(img_h)
        w = max(1.0, round(h * ratio))
    return clamp_crop_rect(QRectF(cx - w / 2.0, cy - h / 2.0, w, h), img_w, img_h)


def resize_crop_handle(
    start_rect: QRectF,
    handle: str,
    dx: float,
    dy: float,
    img_w: int,
    img_h: int,
    ratio: float | None,
) -> QRectF:
    """Resize crop box from one of 8 handles ('nw','n','ne','e','se','s','sw','w') in image pixels."""
    sx = -1 if "w" in handle else (1 if "e" in handle else 0)
    sy = -1 if "n" in handle else (1 if "s" in handle else 0)

    if not ratio or ratio <= 0:
        x0 = start_rect.left()
        y0 = start_rect.top()
        x1 = start_rect.right()
        y1 = start_rect.bottom()
        if sx < 0:
            x0 = max(0.0, min(x1 - 1.0, round(x0 + dx)))
        elif sx > 0:
            x1 = min(float(img_w), max(x0 + 1.0, round(x1 + dx)))
        if sy < 0:
            y0 = max(0.0, min(y1 - 1.0, round(y0 + dy)))
        elif sy > 0:
            y1 = min(float(img_h), max(y0 + 1.0, round(y1 + dy)))
        return QRectF(x0, y0, x1 - x0, y1 - y0)

    # Ratio-locked resize anchored at opposite edge/corner
    ax = start_rect.right() if sx < 0 else (start_rect.left() if sx > 0 else start_rect.center().x())
    ay = start_rect.bottom() if sy < 0 else (start_rect.top() if sy > 0 else start_rect.center().y())

    avail_w = (2.0 * min(ax, img_w - ax)) if sx == 0 else (ax if sx < 0 else (img_w - ax))
    avail_h = (2.0 * min(ay, img_h - ay)) if sy == 0 else (ay if sy < 0 else (img_h - ay))

    if sx == 0:
        target_w = (start_rect.height() + dy * sy) * ratio
    elif sy == 0 or abs(dx) >= abs(dy) * ratio:
        target_w = start_rect.width() + dx * sx
    else:
        target_w = (start_rect.height() + dy * sy) * ratio

    target_w = max(1.0, min(target_w, avail_w, avail_h * ratio))
    w = max(1.0, round(target_w))
    h = max(1.0, round(w / ratio))

    x = (ax - w) if sx < 0 else (ax if sx > 0 else round(ax - w / 2.0))
    y = (ay - h) if sy < 0 else (ay if sy > 0 else round(ay - h / 2.0))
    return clamp_crop_rect(QRectF(x, y, w, h), img_w, img_h)


def trim_transparent_bounds(qimg: QImage, padding: int = 0) -> tuple[QRect | None, str]:
    """Find non-zero alpha bounding box (only alpha == 0 is discarded, preserving faint shadows).

    Returns (QRect_or_None, status_notice).
    """
    if qimg.isNull():
        return None, "当前没有图片"
    w, h = qimg.width(), qimg.height()
    if not qimg.hasAlphaChannel():
        return QRect(0, 0, w, h), "此图片不含透明通道，无可去除的透明边"

    import numpy as np

    rgba = qimg.convertToFormat(QImage.Format.Format_RGBA8888)
    bpl = rgba.bytesPerLine()
    ptr = rgba.constBits()
    arr = np.frombuffer(ptr, dtype=np.uint8).reshape((h, bpl))
    alpha = arr[:, : w * 4].reshape((h, w, 4))[:, :, 3]

    ys, xs = np.nonzero(alpha > 0)
    if len(xs) == 0 or len(ys) == 0:
        return None, "整张图片均为完全透明，已保留当前选区"

    pad = max(0, int(padding))
    x0 = max(0, int(xs.min()) - pad)
    y0 = max(0, int(ys.min()) - pad)
    x1 = min(w, int(xs.max()) + 1 + pad)
    y1 = min(h, int(ys.max()) + 1 + pad)

    rect = QRect(x0, y0, x1 - x0, y1 - y0)
    if rect.width() == w and rect.height() == h:
        return rect, "外围没有可去除的完全透明边"
    return rect, f"已定位非透明边界：{rect.width()} × {rect.height()} px（点「应用裁剪」或按 Enter 生效）"


def unique_output_path(directory: str | Path, stem: str, ext: str) -> Path:
    """Return a non-colliding output path in directory."""
    d = Path(directory)
    d.mkdir(parents=True, exist_ok=True)
    if not ext.startswith("."):
        ext = "." + ext
    cand = d / f"{stem}{ext}"
    if not cand.exists():
        return cand
    idx = 1
    while True:
        suffix = f"_副本" if idx == 1 else f"_副本_{idx}"
        cand = d / f"{stem}{suffix}{ext}"
        if not cand.exists():
            return cand
        idx += 1


def save_exported_qimage(
    qimg: QImage,
    dest_path: str | Path,
    fmt: str | None = None,
    quality: int = 92,
    max_edge: int = 0,
) -> tuple[bool, str]:
    """Save QImage to PNG/JPEG/WEBP/TIFF/BMP/PDF preserving PNG/WEBP/TIFF alpha channel."""
    if qimg.isNull():
        return False, "空白图片无法导出"

    out_img = qimg
    if max_edge > 0 and (out_img.width() > max_edge or out_img.height() > max_edge):
        out_img = out_img.scaled(
            QSize(max_edge, max_edge),
            Qt.AspectRatioMode.KeepAspectRatio,
            Qt.TransformationMode.SmoothTransformation,
        )

    dest = Path(dest_path)
    ext = (fmt or dest.suffix).lstrip(".").upper()
    if ext == "JPG":
        ext = "JPEG"
    if ext == "TIF":
        ext = "TIFF"

    try:
        dest.parent.mkdir(parents=True, exist_ok=True)
        if ext == "PDF":
            writer = QPdfWriter(str(dest))
            writer.setResolution(300)
            pt_w = out_img.width() * 72.0 / 300.0
            pt_h = out_img.height() * 72.0 / 300.0
            writer.setPageLayout(
                QPageLayout(
                    QPageSize(QSizeF(pt_w, pt_h), QPageSize.Unit.Point),
                    QPageLayout.Orientation.Portrait,
                    QMarginsF(0, 0, 0, 0),
                )
            )
            p = QPainter(writer)
            p.drawImage(p.viewport(), out_img)
            p.end()
            return True, str(dest)

        if ext in ("JPEG", "BMP") and out_img.hasAlphaChannel():
            # Composite onto white for opaque-only target formats
            flat = QImage(out_img.size(), QImage.Format.Format_RGB888)
            flat.fill(Qt.GlobalColor.white)
            p = QPainter(flat)
            p.drawImage(0, 0, out_img)
            p.end()
            out_img = flat

        q_arg = quality if ext in ("JPEG", "WEBP") else -1
        ok = out_img.save(str(dest), ext, q_arg)
        if not ok:
            # Fallback via Pillow (e.g. TIFF/WEBP special modes)
            from PIL import Image

            rgba = out_img.convertToFormat(QImage.Format.Format_RGBA8888)
            w, h = rgba.width(), rgba.height()
            bpl = rgba.bytesPerLine()
            raw = bytes(memoryview(rgba.constBits())[: h * bpl])
            pil_im = Image.frombuffer("RGBA", (w, h), raw, "raw", "RGBA", bpl, 1).copy()
            if ext in ("JPEG", "BMP"):
                pil_im = pil_im.convert("RGB")
            pil_im.save(str(dest), format=ext, quality=quality)
        return True, os.path.normpath(str(dest))
    except Exception as exc:
        return False, f"导出失败: {exc}"
