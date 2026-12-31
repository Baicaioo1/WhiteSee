"""Persistent application configuration manager."""

from __future__ import annotations

import json
import os
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any


class WindowStrategy:
    """Window sizing strategies inspired by macOS Picview."""

    SMART_FIT = "smart_fit"          # Smaller than window: 1:1; larger: fit canvas
    ADAPT_WINDOW = "adapt_window"    # Resize window to fit image aspect ratio
    FIT_WINDOW = "fit_window"        # Fixed window, always scale image to fit
    ACTUAL_SIZE = "actual_size"      # Always open at 100% (1:1)
    FILL_WINDOW = "fill_window"      # Scale image to fill window viewport

    LABELS = {
        SMART_FIT: "智能适应（小图原尺寸，大图适应窗口）",
        ADAPT_WINDOW: "窗口自适应图片尺寸",
        FIT_WINDOW: "固定窗口 · 适应画布",
        ACTUAL_SIZE: "始终实际大小 (1:1)",
        FILL_WINDOW: "固定窗口 · 铺满画布",
    }


class SortMode:
    NAME = "name"
    DATE = "date"
    SIZE = "size"
    EXT = "ext"

    LABELS = {
        NAME: "名称（自然排序）",
        DATE: "修改时间",
        SIZE: "文件大小",
        EXT: "文件类型",
    }


class DoubleClickAction:
    """User-selectable action when double-clicking the image canvas."""

    FULLSCREEN = "fullscreen"        # Toggle immersive fullscreen
    SMART_ZOOM = "smart_zoom"        # Zoom in (1:1 or 200% at cursor) <-> Fit
    ACTUAL_SIZE = "actual_size"      # Strict 1:1 (100%) <-> Fit

    LABELS = {
        FULLSCREEN: "切换全屏（再次双击退出全屏）",
        SMART_ZOOM: "放大图片 / 还原（定点放大 1:1 或 200%）",
        ACTUAL_SIZE: "切换 1:1 实际大小 / 适应窗口",
    }


class OpeningMode:
    """Multi-window behavior when opening media from another folder or Explorer."""

    DIFFERENT_FOLDER = "different_folder"
    SINGLE_WINDOW = "single"
    MULTI_WINDOW = "multiple"

    LABELS = {
        DIFFERENT_FOLDER: "不同文件夹新建窗口（推荐）",
        SINGLE_WINDOW: "单窗口（始终替换当前窗口）",
        MULTI_WINDOW: "多窗口（每次打开新建窗口）",
    }


@dataclass
class AppConfig:
    window_strategy: str = WindowStrategy.SMART_FIT
    double_click_action: str = DoubleClickAction.FULLSCREEN
    opening_mode: str = OpeningMode.DIFFERENT_FOLDER
    sort_mode: str = SortMode.NAME
    sort_descending: bool = False
    recursive_scan: bool = False
    wheel_action: str = "zoom"  # "zoom" or "navigate"
    filmstrip_wheel_scroll: bool = True
    pan_button: str = "both"  # "left", "middle", "both"
    auto_hide_ui: bool = True
    auto_hide_video_controls: bool = True
    auto_hide_delay_ms: int = 1800
    canvas_bg_mode: str = "dark"  # "dark", "light", "custom"
    custom_canvas_color: str = "#202124"
    enable_frosted_glass: bool = True
    show_checkerboard: bool = True
    checker_tone: str = "soft"  # "soft", "graphite", "classic"
    checker_size: int = 12  # 8 (small), 12 (medium), 18 (large)
    crop_grid: bool = True
    global_hotkey_enabled: bool = True
    show_filmstrip: bool = False
    show_info_panel: bool = False
    smooth_zoom: bool = True
    loop_navigation: bool = True
    slideshow_interval_sec: float = 3.0
    always_on_top: bool = False
    background_opacity: int = 216  # 150..255
    confirm_delete: bool = False
    enable_recent_files: bool = True
    video_volume: int = 100  # 0..100
    video_muted: bool = False
    auto_register_openwith: bool = True
    associated_extensions: list[str] = field(default_factory=list)
    ocr_language: str = "auto"  # "auto", "zh-Hans-CN", "en-US", etc.
    auto_ocr_enabled: bool = True
    gallery_thumb_size: int = 180
    filmstrip_thumb_size: int = 68
    info_panel_width: int = 290
    info_histogram_expanded: bool = True
    auto_check_updates: bool = True
    ignored_update_version: str = ""
    mute_update_prompts: bool = False
    last_seen_version: str = ""
    window_width: int = 1080
    window_height: int = 720
    recent_files: list[str] = field(default_factory=list)


def get_config_dir() -> Path:
    candidates: list[Path] = []
    appdata = os.environ.get("APPDATA")
    if appdata:
        candidates.append(Path(appdata) / "WhiteSee")
    candidates.append(Path.home() / ".whitesee")
    candidates.append(Path(__file__).resolve().parents[2] / ".config")
    for base in candidates:
        try:
            base.mkdir(parents=True, exist_ok=True)
            return base
        except OSError:
            continue
    return Path.cwd()


class ConfigManager:
    """Loads and saves AppConfig to JSON."""

    def __init__(self) -> None:
        self._path = get_config_dir() / "config.json"
        self.data = self._load()

    def _load(self) -> AppConfig:
        if not self._path.exists():
            return AppConfig()
        try:
            raw: dict[str, Any] = json.loads(self._path.read_text(encoding="utf-8"))
            valid_fields = set(AppConfig.__dataclass_fields__.keys())
            filtered = {k: v for k, v in raw.items() if k in valid_fields}
            # Do not read recent_files record at all when the feature is disabled
            if not filtered.get("enable_recent_files", True):
                filtered.pop("recent_files", None)
            # InfoPanel / histogram is strictly session-only and must never auto-open on launch
            filtered["show_info_panel"] = False
            return AppConfig(**filtered)
        except Exception:
            return AppConfig()

    def save(self) -> None:
        try:
            payload = asdict(self.data)
            payload["show_info_panel"] = False
            if not self.data.enable_recent_files:
                payload["recent_files"] = []
            self._path.write_text(
                json.dumps(payload, ensure_ascii=False, indent=2),
                encoding="utf-8",
            )
        except Exception:
            pass

    def get_recent_files(self) -> list[str]:
        if not self.data.enable_recent_files:
            return []
        return list(self.data.recent_files)

    def add_recent(self, path: str) -> None:
        if not self.data.enable_recent_files:
            return
        norm = os.path.normpath(path)
        recents = [p for p in self.data.recent_files if os.path.normpath(p) != norm]
        recents.insert(0, norm)
        self.data.recent_files = recents[:12]
        self.save()

    def clear_recent(self) -> None:
        self.data.recent_files = []
        self.save()
