"""Dark frosted-glass theme (macOS Picview inspired) and resolution-independent vector SVG icons."""

from __future__ import annotations

from functools import lru_cache
from pathlib import Path
import sys

from PySide6.QtCore import QByteArray, QLineF, QPoint, QRect, QRectF, QSize, Qt
from PySide6.QtGui import (
    QBrush,
    QColor,
    QFont,
    QFontMetrics,
    QIcon,
    QIconEngine,
    QImage,
    QLinearGradient,
    QPainter,
    QPainterPath,
    QPen,
    QPixmap,
    QTransform,
)
from PySide6.QtSvg import QSvgRenderer
from PySide6.QtWidgets import QPushButton

# Crisp 24x24 pixel-grid-aligned Lucide / SF-Symbols-inspired vector paths
_ICON_PATHS: dict[str, str] = {
    "prev": '<polyline points="15 18 9 12 15 6"/>',
    "next": '<polyline points="9 18 15 12 9 6"/>',
    "zoom_in": '<circle cx="11" cy="11" r="7"/><line x1="20" y1="20" x2="16.2" y2="16.2"/><line x1="11" y1="8" x2="11" y2="14"/><line x1="8" y1="11" x2="14" y2="11"/>',
    "zoom_out": '<circle cx="11" cy="11" r="7"/><line x1="20" y1="20" x2="16.2" y2="16.2"/><line x1="8" y1="11" x2="14" y2="11"/>',
    "fit": '<path d="M8 3H5a2 2 0 0 0-2 2v3m18 0V5a2 2 0 0 0-2-2h-3m0 18h3a2 2 0 0 0 2-2v-3M3 16v3a2 2 0 0 0 2 2h3"/>',
    "actual": '<rect x="3" y="5" width="18" height="14" rx="2.5"/><line x1="8.5" y1="9" x2="8.5" y2="15"/><line x1="15.5" y1="9" x2="15.5" y2="15"/><circle cx="12" cy="10.3" r="0.8" fill="currentColor"/><circle cx="12" cy="13.7" r="0.8" fill="currentColor"/>',
    "rotate_left": '<path d="M3 12a9 9 0 1 0 3-6.7L3 8"/><polyline points="3 3 3 8 8 8"/>',
    "rotate_right": '<path d="M21 12a9 9 0 1 1-3-6.7L21 8"/><polyline points="21 3 21 8 16 8"/>',
    "flip_h": '<path d="M8 4H5a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h3"/><path d="M16 4h3a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2h-3"/><line x1="12" y1="3" x2="12" y2="21" stroke-dasharray="2.5 2.5"/>',
    "flip_v": '<path d="M20 8V5a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v3"/><path d="M20 16v3a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-3"/><line x1="3" y1="12" x2="21" y2="12" stroke-dasharray="2.5 2.5"/>',
    "pin": '<line x1="12" y1="17" x2="12" y2="22"/><path d="M5 17h14v-1.5L17 14V9l1.5-2V5h-13v2L7 9v5l-2 1.5V17z"/>',
    "ocr": '<path d="M4 8V6a2 2 0 0 1 2-2h2"/><path d="M16 4h2a2 2 0 0 1 2 2v2"/><path d="M20 16v2a2 2 0 0 1-2 2h-2"/><path d="M8 20H6a2 2 0 0 1-2-2v-2"/><line x1="8" y1="9.5" x2="16" y2="9.5"/><line x1="12" y1="9.5" x2="12" y2="16.5"/>',
    "gallery": '<rect x="3.5" y="3.5" width="7" height="7" rx="1.5"/><rect x="13.5" y="3.5" width="7" height="7" rx="1.5"/><rect x="13.5" y="13.5" width="7" height="7" rx="1.5"/><rect x="3.5" y="13.5" width="7" height="7" rx="1.5"/>',
    "filmstrip": '<rect x="2.5" y="4" width="19" height="16" rx="2"/><line x1="2.5" y1="15" x2="21.5" y2="15"/><line x1="7.5" y1="15" x2="7.5" y2="20"/><line x1="12" y1="15" x2="12" y2="20"/><line x1="16.5" y1="15" x2="16.5" y2="20"/>',
    "info": '<circle cx="12" cy="12" r="9"/><line x1="12" y1="16" x2="12" y2="11.5"/><circle cx="12" cy="8.2" r="0.9" fill="currentColor" stroke="none"/>',
    "copy": '<rect x="9" y="9" width="11" height="11" rx="2"/><path d="M5 15H4.5A1.5 1.5 0 0 1 3 13.5v-9A1.5 1.5 0 0 1 4.5 3h9A1.5 1.5 0 0 1 15 4.5V5"/>',
    "trash": '<line x1="4" y1="6" x2="20" y2="6"/><path d="M18 6l-1 13a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2L6 6"/><line x1="10" y1="10.5" x2="10" y2="16.5"/><line x1="14" y1="10.5" x2="14" y2="16.5"/><path d="M9 6V4a1 1 0 0 1 1-1h4a1 1 0 0 1 1 1v2"/>',
    "fullscreen": '<polyline points="15 3 21 3 21 9"/><polyline points="9 21 3 21 3 15"/><line x1="21" y1="3" x2="14" y2="10"/><line x1="3" y1="21" x2="10" y2="14"/>',
    "exit_fullscreen": '<polyline points="4 14 10 14 10 20"/><polyline points="20 10 14 10 14 4"/><line x1="14" y1="10" x2="21" y2="3"/><line x1="3" y1="21" x2="10" y2="14"/>',
    "settings": '<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9c.26.604.852.997 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z"/>',
    "folder": '<path d="M21 19a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h4.5l2 2.5H19a2 2 0 0 1 2 2z"/>',
    "image": '<rect x="3" y="3" width="18" height="18" rx="2.5"/><circle cx="8.5" cy="8.5" r="1.6"/><polyline points="21 15 16 10 5 21"/>',
    "play": '<polygon points="7 5 19 12 7 19 7 5"/>',
    "pause": '<rect x="6.5" y="5" width="3.8" height="14" rx="1"/><rect x="13.7" y="5" width="3.8" height="14" rx="1"/>',
    "step_back": '<polygon points="18 19 9 12 18 5 18 19"/><line x1="6" y1="18" x2="6" y2="6"/>',
    "step_forward": '<polygon points="6 5 15 12 6 19 6 5"/><line x1="18" y1="6" x2="18" y2="18"/>',
    "close": '<line x1="17.5" y1="6.5" x2="6.5" y2="17.5"/><line x1="6.5" y1="6.5" x2="17.5" y2="17.5"/>',
    "minimize": '<line x1="6" y1="12" x2="18" y2="12"/>',
    "maximize": '<rect x="5.5" y="5.5" width="13" height="13" rx="2"/>',
    "restore": '<rect x="7" y="7" width="11.5" height="11.5" rx="1.8"/><path d="M5 15V6.5A1.5 1.5 0 0 1 6.5 5H15"/>',
    "top": '<line x1="12" y1="19" x2="12" y2="6"/><polyline points="6.5 11.5 12 6 17.5 11.5"/><line x1="5" y1="3.5" x2="19" y2="3.5"/>',
    "window_mode": '<rect x="3" y="4" width="18" height="16" rx="2.2"/><line x1="3" y1="8.8" x2="21" y2="8.8"/><polyline points="9 14.2 11.2 16.4 15.5 12"/>',
    "search": '<circle cx="11" cy="11" r="7"/><line x1="20" y1="20" x2="16.2" y2="16.2"/>',
    "recursive": '<path d="M3 7h5l2 2h11v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7z"/><line x1="12" y1="12.5" x2="12" y2="16.5"/><line x1="10" y1="14.5" x2="14" y2="14.5"/>',
    "slideshow": '<rect x="2.5" y="4" width="19" height="13.5" rx="2"/><polygon points="10 8 15.5 10.8 10 13.5 10 8"/><line x1="8" y1="20.5" x2="16" y2="20.5"/>',
    "external": '<path d="M18 13v5a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h5"/><polyline points="15 3 21 3 21 9"/><line x1="10" y1="14" x2="21" y2="3"/>',
    "opacity": '<path d="M12 3l5.5 5.7a7.8 7.8 0 1 1-11 0z"/>',
    "crop": '<path d="M6 2v14a2 2 0 0 0 2 2h14"/><path d="M18 22V8a2 2 0 0 0-2-2H2"/>',
    "export": '<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><polyline points="7 10 12 15 17 10"/><line x1="12" y1="15" x2="12" y2="3"/>',
    "undo": '<path d="M3 7v6h6"/><path d="M21 17a9 9 0 0 0-9-9 9 9 0 0 0-6 2.3L3 13"/>',
    "swap": '<polyline points="17 8 21 12 17 16"/><polyline points="7 8 3 12 7 16"/><line x1="3" y1="12" x2="21" y2="12"/>',
    "trim": '<rect x="3" y="3" width="18" height="18" rx="2" stroke-dasharray="3 3"/><rect x="7" y="7" width="10" height="10" rx="1.5"/>',
    "note": '<path d="M15.5 3H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2V8.5L15.5 3Z"/><polyline points="15 3 15 9 21 9"/>',
    "camera": '<path d="M23 19a2 2 0 0 1-2 2H3a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h4l2-3h6l2 3h4a2 2 0 0 1 2 2z"/><circle cx="12" cy="13" r="4"/>',
    "volume_on": '<polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><path d="M15.54 8.46a5 5 0 0 1 0 7.07"/><path d="M19.07 4.93a10 10 0 0 1 0 14.14"/>',
    "volume_off": '<polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><line x1="23" y1="9" x2="17" y2="15"/><line x1="17" y1="9" x2="23" y2="15"/>',
    "update": '<polyline points="23 4 23 10 17 10"/><path d="M20.49 15a9 9 0 1 1-2.12-9.36L23 10"/>',
    "film": '<rect x="2" y="4" width="20" height="16" rx="2"/><line x1="7" y1="4" x2="7" y2="20"/><line x1="17" y1="4" x2="17" y2="20"/><line x1="2" y1="12" x2="22" y2="12"/><line x1="2" y1="8" x2="7" y2="8"/><line x1="2" y1="16" x2="7" y2="16"/><line x1="17" y1="8" x2="22" y2="8"/><line x1="17" y1="16" x2="22" y2="16"/>',
    "check": '<polyline points="20 6 9 17 4 12"/>',
}

# Keep Python references alive so C++ QIcon never outlives Python QIconEngine wrapper
_LIVE_ENGINES: list[QIconEngine] = []


class VectorSvgIconEngine(QIconEngine):
    """True resolution-independent vector QIconEngine.

    Renders SVG vectors directly onto the target QPainter at exact physical device pixels
    (100%, 125%, 150%, 175%, 200%, 250%, 300% DPI) with zero bitmap upscaling/downscaling blur.
    """

    def __init__(self, svg_bytes: bytes) -> None:
        super().__init__()
        self._svg_bytes = svg_bytes
        self._renderer = QSvgRenderer(QByteArray(svg_bytes))

    def clone(self) -> QIconEngine:
        eng = VectorSvgIconEngine(self._svg_bytes)
        _LIVE_ENGINES.append(eng)
        return eng

    def paint(self, painter: QPainter, rect: QRect, mode, state) -> None:
        if rect.isEmpty():
            return
        # Render vector paths directly onto the target painter to avoid DPR-mismatch bitmap blur/jaggies.
        painter.save()
        painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        if mode == QIcon.Mode.Disabled:
            painter.setOpacity(painter.opacity() * 0.45)
        self._renderer.render(painter, QRectF(rect))
        painter.restore()

    def pixmap(self, size: QSize, mode, state) -> QPixmap:
        return self.scaledPixmap(size, mode, state, 1.0)

    def scaledPixmap(self, size: QSize, mode, state, scale: float) -> QPixmap:
        if size.isEmpty():
            return QPixmap()
        dpr = max(1.0, float(scale))
        px_w = max(1, int(round(size.width() * dpr)))
        px_h = max(1, int(round(size.height() * dpr)))
        pm = QPixmap(px_w, px_h)
        pm.fill(Qt.GlobalColor.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        self._renderer.render(p, QRectF(0.0, 0.0, float(px_w), float(px_h)))
        p.end()
        # Match exact ratio so Qt never performs a secondary bilinear resample
        pm.setDevicePixelRatio(px_w / max(1, size.width()))
        return pm


@lru_cache(maxsize=256)
def get_icon(name: str, color: str = "#F1F5F9", size: int = 18) -> QIcon:
    """Return a pure vector QIcon that renders razor-sharp at any DPI scale."""
    paths = _ICON_PATHS.get(name, _ICON_PATHS["image"])
    svg = (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" '
        f'fill="none" color="{color}" stroke="{color}" stroke-width="1.8" '
        f'stroke-linecap="round" stroke-linejoin="round">'
        f"{paths}</svg>"
    ).encode("utf-8")
    eng = VectorSvgIconEngine(svg)
    _LIVE_ENGINES.append(eng)
    return QIcon(eng)


BLUE_MOUNTAIN_FALLBACK_SVG = b"""
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
  <defs>
    <linearGradient id="tileBg" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#FFFFFF"/>
      <stop offset="100%" stop-color="#F2F6FC"/>
    </linearGradient>
    <linearGradient id="cardBack" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="#38BDF8"/>
      <stop offset="100%" stop-color="#0284C7"/>
    </linearGradient>
    <linearGradient id="cardFront" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="#2563EB"/>
      <stop offset="100%" stop-color="#1D4ED8"/>
    </linearGradient>
  </defs>
  <rect x="4" y="4" width="56" height="56" rx="14" fill="url(#tileBg)" stroke="#CBD5E1" stroke-opacity="0.7" stroke-width="1"/>
  <rect x="18" y="14" width="32" height="26" rx="6" fill="url(#cardBack)" opacity="0.88" transform="rotate(6 34 27)"/>
  <rect x="13" y="20" width="34" height="28" rx="6.5" fill="url(#cardFront)"/>
  <circle cx="23" cy="29" r="3.6" fill="#BAE6FD"/>
  <path d="M15 45 L26 33 L34 41 L40 35 L46 45 Z" fill="#FFFFFF" fill-opacity="0.95"/>
</svg>
"""


def _find_official_icon_png() -> Path | None:
    roots: list[Path] = []
    if getattr(sys, "frozen", False) and hasattr(sys, "_MEIPASS"):
        roots.append(Path(getattr(sys, "_MEIPASS")))
    roots.append(Path(__file__).resolve().parents[2])
    for r in roots:
        for rel in ("assets/app_icon_256.png", "assets/WhiteSee-AppIcon.png"):
            p = r / rel
            if p.exists():
                return p
    return None


@lru_cache(maxsize=8)
def get_app_icon(size: int = 64) -> QIcon:
    """Return the official WhiteSee blue-mountain icon synchronized with the macOS app."""
    png_path = _find_official_icon_png()
    if png_path is not None:
        src = QImage(str(png_path))
        if not src.isNull():
            icon = QIcon()
            for px in (16, 20, 24, 32, 40, 48, 64, 96, 128, 256):
                scaled = src.scaled(
                    px, px,
                    Qt.AspectRatioMode.KeepAspectRatio,
                    Qt.TransformationMode.SmoothTransformation,
                )
                icon.addPixmap(QPixmap.fromImage(scaled))
            return icon
    eng = VectorSvgIconEngine(BLUE_MOUNTAIN_FALLBACK_SVG)
    _LIVE_ENGINES.append(eng)
    return QIcon(eng)


DARK_GLASS_QSS = """
* {
    font-family: "Segoe UI Variable Text", "Microsoft YaHei UI", "Segoe UI", sans-serif;
    outline: none;
}

QWidget {
    color: #EAECEF;
    selection-background-color: #0A84FF;
    selection-color: #FFFFFF;
}

QToolTip {
    background-color: rgba(14, 15, 20, 240);
    color: #F3F4F6;
    border: 1px solid rgba(255, 255, 255, 32);
    border-radius: 8px;
    padding: 5px 10px;
    font-size: 12px;
}

QMenu {
    background-color: rgba(15, 16, 21, 242);
    border: 1px solid rgba(255, 255, 255, 30);
    border-radius: 10px;
    padding: 5px;
}

QMenu::item {
    padding: 6px 26px 6px 12px;
    border-radius: 6px;
    color: #E6E8EC;
    font-size: 12.5px;
}

QMenu::item:selected {
    background-color: #0A84FF;
    color: #FFFFFF;
}

QMenu::item:disabled {
    color: rgba(148, 163, 184, 145);
    background-color: transparent;
}

QMenu::right-arrow {
    width: 10px;
    height: 10px;
    margin-right: 6px;
}

QMenu::separator {
    height: 1px;
    background: rgba(255, 255, 255, 22);
    margin: 5px 8px;
}

QScrollBar:vertical {
    background: transparent;
    width: 7px;
    margin: 2px;
}
QScrollBar::handle:vertical {
    background: rgba(255, 255, 255, 52);
    border-radius: 3px;
    min-height: 28px;
}
QScrollBar::handle:vertical:hover {
    background: rgba(255, 255, 255, 95);
}
QScrollBar::add-line:vertical, QScrollBar::sub-line:vertical,
QScrollBar::add-page:vertical, QScrollBar::sub-page:vertical {
    background: none;
    height: 0px;
}

QScrollBar:horizontal {
    background: transparent;
    height: 7px;
    margin: 2px;
}
QScrollBar::handle:horizontal {
    background: rgba(255, 255, 255, 52);
    border-radius: 3px;
    min-width: 28px;
}
QScrollBar::handle:horizontal:hover {
    background: rgba(255, 255, 255, 95);
}
QScrollBar::add-line:horizontal, QScrollBar::sub-line:horizontal,
QScrollBar::add-page:horizontal, QScrollBar::sub-page:horizontal {
    background: none;
    width: 0px;
}

QComboBox {
    background-color: rgba(255, 255, 255, 16);
    border: 1px solid rgba(255, 255, 255, 24);
    border-radius: 7px;
    padding: 5px 10px;
    color: #F0F2F5;
    font-size: 13px;
}
QComboBox:hover {
    background-color: rgba(255, 255, 255, 24);
}
QComboBox::drop-down {
    border: none;
    width: 22px;
}
QComboBox QAbstractItemView {
    background-color: #1D1F27;
    border: 1px solid rgba(255, 255, 255, 28);
    border-radius: 8px;
    padding: 4px;
    selection-background-color: #0A84FF;
    color: #EAECEF;
}

QSlider::groove:horizontal {
    height: 4px;
    background: rgba(255, 255, 255, 36);
    border-radius: 2px;
}
QSlider::sub-page:horizontal {
    background: #0A84FF;
    border-radius: 2px;
}
QSlider::handle:horizontal {
    background: #FFFFFF;
    width: 12px;
    height: 12px;
    margin: -4px 0;
    border-radius: 6px;
}
"""


def make_glass_panel_style(radius: int = 14, alpha: int = 184) -> str:
    return (
        f"background-color: rgba(12, 13, 17, {alpha});"
        f"border: 1px solid rgba(255, 255, 255, 28);"
        f"border-radius: {radius}px;"
    )


def paint_frosted_panel(
    widget,
    painter: QPainter,
    radius: float = 14.0,
    tint: QColor | None = None,
    border_alpha: int = 34,
    circle: bool = False,
    edge_mode: str = "all",
) -> None:
    """Paint crisp anti-aliased obsidian frosted glass sampling the window's blurred canvas backdrop."""
    w = float(widget.width())
    h = float(widget.height())
    if w <= 2.0 or h <= 2.0:
        return

    painter.save()
    painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
    painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)

    path = QPainterPath()
    if circle:
        side = max(2.0, min(w, h) - 2.0)
        sq = QRectF((w - side) * 0.5, (h - side) * 0.5, side, side)
        path.addEllipse(sq)
    elif radius > 0.0 and edge_mode == "all":
        # Inset 1px so subpixel AA coverage halo is never hard-clipped by the widget boundary.
        rect_f = QRectF(1.0, 1.0, max(1.0, w - 2.0), max(1.0, h - 2.0))
        r = min(float(radius), rect_f.width() * 0.5, rect_f.height() * 0.5)
        path.addRoundedRect(rect_f, r, r)
    else:
        path.addRect(QRectF(0.0, 0.0, w, h))

    win = widget.window() if hasattr(widget, "window") else None
    if (win is None or not hasattr(win, "get_blurred_backdrop")) and hasattr(widget, "parentWidget"):
        pw = widget.parentWidget()
        if pw is not None:
            win = pw.window()
    if win is not None and hasattr(win, "get_blurred_backdrop"):
        backdrop = win.get_blurred_backdrop()
        if (
            backdrop is not None
            and not backdrop.isNull()
            and win.width() > 0
            and win.height() > 0
        ):
            # Walk relative positions up to `win` instead of canvas.mapFrom, which returned (-win.x, -win.y) on Windows.
            if hasattr(widget, "window") and widget.window() is win:
                tx = 0
                ty = 0
                cur = widget
                while cur is not None and cur is not win:
                    tx += cur.x()
                    ty += cur.y()
                    cur = cur.parentWidget()
                tl = QPoint(tx, ty)
            else:
                tl = win.mapFromGlobal(widget.mapToGlobal(QPoint(0, 0)))
            bw = float(backdrop.width())
            bh = float(backdrop.height())
            sx = bw / float(max(1, win.width()))
            sy = bh / float(max(1, win.height()))
            src_w = min(bw, max(1.0, w * sx))
            src_h = min(bh, max(1.0, h * sy))
            src_x = max(0.0, min(bw - src_w, tl.x() * sx))
            src_y = max(0.0, min(bh - src_h, tl.y() * sy))
            # Use transformed QBrush inside fillPath for smooth subpixel AA (avoids 1-bit setClipPath jaggies).
            brush = QBrush(backdrop)
            tr = QTransform()
            tr.scale(w / max(1e-6, src_w), h / max(1e-6, src_h))
            tr.translate(-src_x, -src_y)
            brush.setTransform(tr)
            painter.fillPath(path, brush)

    fill_col = tint if tint is not None else QColor(12, 13, 17, 168)
    painter.fillPath(path, fill_col)

    if h >= 16.0 and edge_mode == "all":
        sheen = QLinearGradient(0.0, 0.0, 0.0, min(h * 0.35, 16.0))
        sheen.setColorAt(0.0, QColor(255, 255, 255, 18))
        sheen.setColorAt(1.0, QColor(255, 255, 255, 0))
        painter.fillPath(path, sheen)

    if border_alpha > 0:
        pen = QPen(
            QColor(255, 255, 255, border_alpha),
            1.0,
            Qt.PenStyle.SolidLine,
            Qt.PenCapStyle.RoundCap,
            Qt.PenJoinStyle.RoundJoin,
        )
        painter.setPen(pen)
        painter.setBrush(Qt.BrushStyle.NoBrush)
        if edge_mode == "bottom":
            painter.drawLine(QLineF(0.0, h - 0.5, w, h - 0.5))
        elif edge_mode == "top":
            painter.drawLine(QLineF(0.0, 0.5, w, 0.5))
        elif edge_mode == "left":
            painter.drawLine(QLineF(0.5, 0.0, 0.5, h))
        else:
            painter.drawPath(path)

    painter.restore()


class SmoothButton(QPushButton):
    """Vector anti-aliased rounded button avoiding Qt QSS border-radius jaggies on HiDPI displays."""

    def __init__(
        self,
        text: str = "",
        parent=None,
        *,
        radius: float = 8.0,
        bg: QColor | None = None,
        hover_bg: QColor | None = None,
        pressed_bg: QColor | None = None,
        border: QColor | None = None,
        hover_border: QColor | None = None,
        text_color: QColor | None = None,
        hover_text_color: QColor | None = None,
        disabled_text_color: QColor | None = None,
        font_size: int = 12,
        font_weight: int | QFont.Weight = QFont.Weight.Medium,
        pad_x: int = 12,
        pad_y: int = 5,
        align_left: bool = False,
        icon_gap: int = 6,
    ) -> None:
        super().__init__(text, parent)
        self._radius = float(radius)
        self._bg = bg if bg is not None else QColor(255, 255, 255, 16)
        self._hover_bg = hover_bg if hover_bg is not None else QColor(255, 255, 255, 30)
        self._pressed_bg = pressed_bg if pressed_bg is not None else QColor(255, 255, 255, 42)
        self._border = border
        self._hover_border = hover_border if hover_border is not None else border
        self._text_color = text_color if text_color is not None else QColor("#E2E8F0")
        self._hover_text_color = hover_text_color if hover_text_color is not None else QColor("#FFFFFF")
        self._disabled_text_color = disabled_text_color if disabled_text_color is not None else QColor("#64748B")
        self._pad_x = int(pad_x)
        self._pad_y = int(pad_y)
        self._align_left = bool(align_left)
        self._icon_gap = int(icon_gap)
        self._hovered = False
        self._pressed = False

        f = self.font()
        f.setPixelSize(int(font_size))
        f.setWeight(QFont.Weight(font_weight) if not isinstance(font_weight, QFont.Weight) else font_weight)
        self.setFont(f)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self.setStyleSheet("QPushButton { background: transparent; border: none; padding: 0px; }")

    def set_palette(
        self,
        *,
        bg: QColor | None = None,
        hover_bg: QColor | None = None,
        pressed_bg: QColor | None = None,
        border: QColor | None = None,
        hover_border: QColor | None = None,
        text_color: QColor | None = None,
        hover_text_color: QColor | None = None,
        font_weight: int | QFont.Weight | None = None,
    ) -> None:
        if bg is not None:
            self._bg = bg
        if hover_bg is not None:
            self._hover_bg = hover_bg
        if pressed_bg is not None:
            self._pressed_bg = pressed_bg
        self._border = border
        self._hover_border = hover_border if hover_border is not None else border
        if text_color is not None:
            self._text_color = text_color
        if hover_text_color is not None:
            self._hover_text_color = hover_text_color
        if font_weight is not None:
            f = self.font()
            f.setWeight(QFont.Weight(font_weight) if not isinstance(font_weight, QFont.Weight) else font_weight)
            self.setFont(f)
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

    def mousePressEvent(self, event) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self._pressed = True
            self.update()
        super().mousePressEvent(event)

    def mouseReleaseEvent(self, event) -> None:
        self._pressed = False
        self.update()
        super().mouseReleaseEvent(event)

    def sizeHint(self) -> QSize:
        label = self.text().strip() if not self.icon().isNull() else self.text()
        fm = QFontMetrics(self.font())
        tw = fm.horizontalAdvance(label) if label else 0
        th = fm.height() if label else 0
        iw = self.iconSize().width() if not self.icon().isNull() else 0
        ih = self.iconSize().height() if not self.icon().isNull() else 0
        gap = self._icon_gap if (iw > 0 and tw > 0) else 0
        w = iw + gap + tw + self._pad_x * 2 + 2
        h = max(ih, th) + self._pad_y * 2 + 2
        return QSize(max(24, w), max(24, h))

    def minimumSizeHint(self) -> QSize:
        return self.sizeHint()

    def paintEvent(self, event) -> None:
        w = float(self.width())
        h = float(self.height())
        if w <= 2.0 or h <= 2.0:
            return
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.TextAntialiasing, True)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)

        rect_f = QRectF(1.0, 1.0, max(1.0, w - 2.0), max(1.0, h - 2.0))
        r = min(self._radius, rect_f.width() * 0.5, rect_f.height() * 0.5)
        path = QPainterPath()
        path.addRoundedRect(rect_f, r, r)

        enabled = self.isEnabled()
        if not enabled:
            fill_col = QColor(self._bg.red(), self._bg.green(), self._bg.blue(), max(0, self._bg.alpha() // 2))
            border_col = QColor(self._border.red(), self._border.green(), self._border.blue(), max(0, self._border.alpha() // 2)) if self._border else None
            txt_col = self._disabled_text_color
        elif self._pressed:
            fill_col = self._pressed_bg
            border_col = self._hover_border
            txt_col = self._hover_text_color
        elif self._hovered:
            fill_col = self._hover_bg
            border_col = self._hover_border
            txt_col = self._hover_text_color
        else:
            fill_col = self._bg
            border_col = self._border
            txt_col = self._text_color

        if fill_col.alpha() > 0:
            p.fillPath(path, fill_col)
        if border_col is not None and border_col.alpha() > 0:
            pen = QPen(border_col, 1.0, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap, Qt.PenJoinStyle.RoundJoin)
            p.setPen(pen)
            p.setBrush(Qt.BrushStyle.NoBrush)
            p.drawPath(path)

        has_icon = not self.icon().isNull()
        label = self.text().strip() if has_icon else self.text()
        iw = self.iconSize().width() if has_icon else 0
        ih = self.iconSize().height() if has_icon else 0
        p.setFont(self.font())
        fm = QFontMetrics(self.font())
        tw = fm.horizontalAdvance(label) if label else 0
        gap = self._icon_gap if (has_icon and label) else 0
        total_w = iw + gap + tw

        if self._align_left:
            x = float(self._pad_x) + 1.0
        else:
            x = (w - total_w) * 0.5
        if has_icon:
            iy = int(round((h - ih) * 0.5))
            ix = int(round(x))
            mode = QIcon.Mode.Normal if enabled else QIcon.Mode.Disabled
            self.icon().paint(p, QRect(ix, iy, iw, ih), Qt.AlignmentFlag.AlignCenter, mode)
            x += iw + gap
        if label:
            p.setPen(txt_col)
            tr = QRectF(x, 0.0, max(1.0, tw + 4.0), h)
            p.drawText(tr, Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignVCenter, label)


def make_icon_btn_style(radius: int = 8, active: bool = False, danger: bool = False) -> str:
    if danger:
        return f"""
        QPushButton {{
            background: transparent;
            border: none;
            border-radius: {radius}px;
            padding: 4px;
        }}
        QPushButton:hover {{
            background: rgba(239, 68, 68, 210);
        }}
        QPushButton:pressed {{
            background: rgba(220, 38, 38, 235);
        }}
        """
    bg = "rgba(10, 132, 255, 215)" if active else "transparent"
    hover = "rgba(10, 132, 255, 240)" if active else "rgba(255, 255, 255, 24)"
    return f"""
    QPushButton {{
        background: {bg};
        border: none;
        border-radius: {radius}px;
        padding: 4px;
    }}
    QPushButton:hover {{
        background: {hover};
    }}
    QPushButton:pressed {{
        background: rgba(255, 255, 255, 38);
    }}
    """


def color_with_alpha(hex_color: str, alpha: int) -> QColor:
    c = QColor(hex_color)
    c.setAlpha(alpha)
    return c
