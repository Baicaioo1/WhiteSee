"""Folder scanning, natural sorting, extension filtering, and supported formats."""

from __future__ import annotations

import os
import re
from pathlib import Path

from .config import SortMode

STANDARD_EXTENSIONS = {
    ".jpg", ".jpeg", ".jpe", ".jfif",
    ".png", ".apng",
    ".webp",
    ".gif",
    ".bmp", ".dib",
    ".tif", ".tiff",
    ".ico", ".cur",
    ".tga", ".ppm", ".pgm", ".pbm", ".pnm", ".qoi",
}

VECTOR_EXTENSIONS = {".svg", ".svgz"}
HEIF_EXTENSIONS = {".heic", ".heif", ".avif"}
PSD_EXTENSIONS = {".psd", ".psb"}
RAW_EXTENSIONS = {
    ".cr2", ".cr3", ".nef", ".nrw", ".arw", ".srf", ".sr2",
    ".dng", ".raf", ".orf", ".rw2", ".pef", ".srw", ".erf",
    ".kdc", ".dcr", ".mrw", ".x3f", ".3fr", ".iiq",
}

IMAGE_EXTENSIONS = (
    STANDARD_EXTENSIONS
    | VECTOR_EXTENSIONS
    | HEIF_EXTENSIONS
    | PSD_EXTENSIONS
    | RAW_EXTENSIONS
)

VIDEO_EXTENSIONS = {".mp4", ".mov", ".m4v", ".mkv", ".webm", ".avi", ".wmv"}

SUPPORTED_EXTENSIONS = IMAGE_EXTENSIONS | VIDEO_EXTENSIONS

LIVE_STILL_EXTENSIONS = {".heic", ".heif", ".jpg", ".jpeg"}

ANIMATED_EXTENSIONS = {".gif", ".webp", ".apng"}

_NATURAL_RE = re.compile(r"(\d+)")


def natural_sort_key(text: str) -> list[int | str]:
    """Windows Explorer-like natural alphanumeric sort key."""
    parts = _NATURAL_RE.split(text.lower())
    return [int(p) if p.isdigit() else p for p in parts]


def is_video_file(path: str | Path) -> bool:
    return Path(path).suffix.lower() in VIDEO_EXTENSIONS


def is_supported_media(path: str | Path) -> bool:
    ext = Path(path).suffix.lower()
    return ext in SUPPORTED_EXTENSIONS


def is_supported_image(path: str | Path) -> bool:
    return is_supported_media(path)


def scan_folder(
    folder: str | Path,
    recursive: bool = False,
    sort_mode: str = SortMode.NAME,
    descending: bool = False,
    ext_filter: set[str] | None = None,
) -> list[str]:
    """Scan a directory for supported media (images & videos) and return sorted absolute paths."""
    root = Path(folder)
    if not root.exists() or not root.is_dir():
        return []

    allowed = ext_filter if ext_filter else SUPPORTED_EXTENSIONS
    found: list[tuple[str, os.stat_result | None]] = []

    if recursive:
        for dirpath, dirnames, filenames in os.walk(root):
            # Skip hidden/system dirs like .git or __pycache__
            dirnames[:] = [
                d for d in dirnames
                if not d.startswith(".") and d.lower() not in {"$recycle.bin", "system volume information"}
            ]
            for name in filenames:
                ext = os.path.splitext(name)[1].lower()
                if ext in allowed:
                    full = os.path.join(dirpath, name)
                    found.append((full, None))
    else:
        try:
            with os.scandir(root) as it:
                for entry in it:
                    if not entry.is_file():
                        continue
                    ext = os.path.splitext(entry.name)[1].lower()
                    if ext in allowed:
                        stat_res = None
                        if sort_mode in (SortMode.DATE, SortMode.SIZE):
                            try:
                                stat_res = entry.stat()
                            except OSError:
                                stat_res = None
                        found.append((entry.path, stat_res))
        except OSError:
            return []

    # Collapse companion .mov files when part of a Live Photo pair (same dir + same stem as still photo)
    if not ext_filter and found:
        live_stems: set[tuple[str, str]] = set()
        for p, _ in found:
            d, fn = os.path.split(p)
            stem, ext = os.path.splitext(fn)
            if ext.lower() in LIVE_STILL_EXTENSIONS:
                live_stems.add((os.path.normcase(d), stem.lower()))
        if live_stems:
            filtered: list[tuple[str, os.stat_result | None]] = []
            for p, st in found:
                d, fn = os.path.split(p)
                stem, ext = os.path.splitext(fn)
                if ext.lower() == ".mov" and (os.path.normcase(d), stem.lower()) in live_stems:
                    continue
                filtered.append((p, st))
            found = filtered

    def _safe_stat(item: tuple[str, os.stat_result | None]) -> os.stat_result | None:
        if item[1] is not None:
            return item[1]
        try:
            return os.stat(item[0])
        except OSError:
            return None

    if sort_mode == SortMode.DATE:
        found.sort(
            key=lambda x: ((_safe_stat(x).st_mtime if _safe_stat(x) else 0.0), natural_sort_key(os.path.basename(x[0]))),
            reverse=descending,
        )
    elif sort_mode == SortMode.SIZE:
        found.sort(
            key=lambda x: ((_safe_stat(x).st_size if _safe_stat(x) else 0), natural_sort_key(os.path.basename(x[0]))),
            reverse=descending,
        )
    elif sort_mode == SortMode.EXT:
        found.sort(
            key=lambda x: (os.path.splitext(x[0])[1].lower(), natural_sort_key(os.path.basename(x[0]))),
            reverse=descending,
        )
    else:
        found.sort(
            key=lambda x: natural_sort_key(os.path.relpath(x[0], root) if recursive else os.path.basename(x[0])),
            reverse=descending,
        )

    return [os.path.normpath(p) for p, _ in found]


def build_file_dialog_filter() -> str:
    exts = " ".join(f"*{e}" for e in sorted(SUPPORTED_EXTENSIONS))
    vid_exts = " ".join(f"*{e}" for e in sorted(VIDEO_EXTENSIONS))
    return (
        f"所有支持的媒体 ({exts});;"
        "常见图片 (*.jpg *.jpeg *.png *.webp *.gif *.bmp *.tiff *.ico);;"
        "苹果/现代格式 (*.heic *.heif *.avif *.svg);;"
        f"视频与实况 ({vid_exts});;"
        "专业/RAW 格式 (*.psd *.cr2 *.cr3 *.nef *.arw *.dng *.raf *.orf *.rw2);;"
        "所有文件 (*.*)"
    )
