#!/usr/bin/env python3
"""Synchronize README.md, windows/README.md, and dual-theme SVG banners from repo metadata.

Single sources of truth:
  - windows/picview/__init__.py (__version__)
  - macos/Info.plist (CFBundleShortVersionString, CFBundleVersion)
  - CHANGELOG.md (## vX.Y.Z entries)
  - windows/picview/core/folder_scanner.py (supported image & video extensions)

Usage:
  python scripts/sync_readme.py            # update files in place
  python scripts/sync_readme.py --check    # exit 1 if any generated file is out of date
"""

from __future__ import annotations

import argparse
import ast
import html
import plistlib
import re
import sys
import urllib.parse
from dataclasses import dataclass
from pathlib import Path

REPO_SLUG = "Baicaioo1/WhiteSee"
FONT_STACK = '"PingFang SC", "Microsoft YaHei", "Hiragino Sans GB", "Noto Sans CJK SC", "Segoe UI", -apple-system, BlinkMacSystemFont, sans-serif'
WIN_LOGO_B64 = (
    "PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIg"
    "ZmlsbD0id2hpdGUiPjxwYXRoIGQ9Ik0wIDMuNDQ5TDkuNzUgMi4xdjkuNDUxSDBtMTAuOTQ5LTkuNjAy"
    "TDI0IDB2MTEuNEgxMC45NDlNMCAxMi42aDkuNzV2OS40NTFMMCAyMC42OTlNMTAuOTQ5IDEyLjZIMjRW"
    "MjRsLTEyLjktMS44MDEiLz48L3N2Zz4="
)
WIN_LOGO_DATA_URI = f"data:image/svg+xml;base64,{WIN_LOGO_B64}"


@dataclass(frozen=True)
class ReleaseNote:
    tag: str
    body: str


@dataclass(frozen=True)
class RepoMeta:
    version: str
    build: str
    releases: list[ReleaseNote]
    standard_exts: list[str]
    vector_exts: list[str]
    heif_exts: list[str]
    psd_exts: list[str]
    raw_exts: list[str]
    video_exts: list[str]

    @property
    def image_count(self) -> int:
        return len(
            set(
                self.standard_exts
                + self.vector_exts
                + self.heif_exts
                + self.psd_exts
                + self.raw_exts
            )
        )

    @property
    def video_count(self) -> int:
        return len(set(self.video_exts))

    @property
    def latest(self) -> ReleaseNote:
        if self.releases:
            return self.releases[0]
        return ReleaseNote(tag=f"v{self.version}", body="- 双端版本已同步更新。")


def _esc(text: str) -> str:
    return html.escape(text, quote=True)


def _display_trim(text: str, max_units: float = 34.0) -> str:
    """Trim mixed CJK/ASCII text cleanly so SVG pills never overflow."""
    units = 0.0
    out: list[str] = []
    for ch in text:
        w = 1.0 if ord(ch) > 127 else 0.56
        if units + w > max_units:
            return "".join(out).rstrip(" ·-,:：；，、") + "…"
        out.append(ch)
        units += w
    return "".join(out)


def _extract_headline(body: str, fallback: str) -> str:
    for line in body.splitlines():
        s = line.strip()
        if not s.startswith("- "):
            continue
        content = s[2:].strip()
        m = re.match(r"\*\*([^*]+)\*\*", content)
        raw = m.group(1) if m else re.split(r"[：:。；;]", content, maxsplit=1)[0]
        raw = re.sub(r"`([^`]*)`", r"\1", raw)
        raw = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", raw)
        raw = re.sub(r"\s+", " ", raw).strip()
        if raw:
            return _display_trim(raw, max_units=22.0)
    return _display_trim(fallback, max_units=22.0)


def _parse_extensions(scanner_path: Path) -> dict[str, list[str]]:
    tree = ast.parse(scanner_path.read_text(encoding="utf-8"), filename=str(scanner_path))
    wanted = {
        "STANDARD_EXTENSIONS",
        "VECTOR_EXTENSIONS",
        "HEIF_EXTENSIONS",
        "PSD_EXTENSIONS",
        "RAW_EXTENSIONS",
        "VIDEO_EXTENSIONS",
    }
    found: dict[str, list[str]] = {}
    for node in tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            name = node.targets[0].id
            if name in wanted:
                val = ast.literal_eval(node.value)
                found[name] = sorted(str(x).lower() for x in val)
    missing = wanted - set(found)
    if missing:
        raise ValueError(f"Missing extension sets in {scanner_path}: {sorted(missing)}")
    return found


def _parse_changelog(changelog_path: Path) -> list[ReleaseNote]:
    text = changelog_path.read_text(encoding="utf-8").replace("\r\n", "\n")
    matches = list(re.finditer(r"^##\s+(v[^\s]+)\b[^\n]*\n", text, re.M))
    releases: list[ReleaseNote] = []
    for i, m in enumerate(matches):
        start = m.end()
        end = matches[i + 1].start() if i + 1 < len(matches) else len(text)
        body = text[start:end].strip()
        releases.append(ReleaseNote(tag=m.group(1).strip(), body=body))
    return releases


def load_repo_meta(root: Path) -> RepoMeta:
    init_text = (root / "windows" / "picview" / "__init__.py").read_text(encoding="utf-8")
    m = re.search(r'__version__\s*=\s*"([^"]+)"', init_text)
    if not m:
        raise ValueError("Cannot parse __version__ from windows/picview/__init__.py")
    win_ver = m.group(1).strip()

    plist = plistlib.loads((root / "macos" / "Info.plist").read_bytes())
    mac_ver = str(plist.get("CFBundleShortVersionString", win_ver)).strip()
    build = str(plist.get("CFBundleVersion", "1")).strip()
    if mac_ver != win_ver:
        raise ValueError(f"Version mismatch: windows={win_ver}, macos={mac_ver}")

    releases = _parse_changelog(root / "CHANGELOG.md")
    exts = _parse_extensions(root / "windows" / "picview" / "core" / "folder_scanner.py")
    return RepoMeta(
        version=win_ver,
        build=build,
        releases=releases,
        standard_exts=exts["STANDARD_EXTENSIONS"],
        vector_exts=exts["VECTOR_EXTENSIONS"],
        heif_exts=exts["HEIF_EXTENSIONS"],
        psd_exts=exts["PSD_EXTENSIONS"],
        raw_exts=exts["RAW_EXTENSIONS"],
        video_exts=exts["VIDEO_EXTENSIONS"],
    )


def _theme(dark: bool) -> dict[str, str]:
    if dark:
        return {
            "bg0": "#090D16",
            "bg1": "#0F172A",
            "bg2": "#111C31",
            "card": "#131D30",
            "card_border": "#26354F",
            "border": "#1F2D46",
            "text": "#F8FAFC",
            "muted": "#A9B8CC",
            "sub": "#CBD5E1",
            "accent": "#38BDF8",
            "accent2": "#60A5FA",
            "accent_soft": "#0C2D48",
            "accent_border": "#1E5B85",
            "green": "#34D399",
            "green_soft": "#0B2E26",
            "amber": "#F59E0B",
            "amber_bar": "#D97706",
            "track": "#1E293B",
            "grid": "#2A3A54",
            "win_bg": "#0B1120",
            "bar_bg": "#151F33",
            "glow_opacity": "0.26",
            "dot_red": "#FF5F57",
            "dot_yellow": "#FEBC2E",
            "dot_green": "#28C840",
            "pill_bg": "#111D32",
        }
    return {
        "bg0": "#F8FAFC",
        "bg1": "#EEF4FB",
        "bg2": "#E5EEF8",
        "card": "#FFFFFF",
        "card_border": "#CBD5E1",
        "border": "#D4E0EE",
        "text": "#0F172A",
        "muted": "#475569",
        "sub": "#334155",
        "accent": "#0284C7",
        "accent2": "#2563EB",
        "accent_soft": "#E0F2FE",
        "accent_border": "#7DD3FC",
        "green": "#059669",
        "green_soft": "#D1FAE5",
        "amber": "#B45309",
        "amber_bar": "#D97706",
        "track": "#E2E8F0",
        "grid": "#CBD5E1",
        "win_bg": "#0E1626",
        "bar_bg": "#18233A",
        "glow_opacity": "0.18",
        "dot_red": "#FF5F57",
        "dot_yellow": "#FEBC2E",
        "dot_green": "#28C840",
        "pill_bg": "#FFFFFF",
    }


def render_hero_svg(meta: RepoMeta, dark: bool) -> str:
    t = _theme(dark)
    headline = _extract_headline(meta.latest.body, f"WhiteSee {meta.latest.tag} 双端同步")
    ver_pill = f"v{meta.version} · Build {meta.build}"
    latest_pill = f"最新 {meta.latest.tag} · {headline}"
    img_vid_pill = f"{meta.image_count}+ 图片 · {meta.video_count} 种视频"
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 920 340" width="920" height="340" role="img" aria-label="{_esc(f'WhiteSee v{meta.version} 跨平台看图与 4K60 视频浏览')}">
  <defs>
    <linearGradient id="ws-bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="{t['bg0']}"/>
      <stop offset="55%" stop-color="{t['bg1']}"/>
      <stop offset="100%" stop-color="{t['bg2']}"/>
    </linearGradient>
    <radialGradient id="ws-glow" cx="76%" cy="46%" r="42%">
      <stop offset="0%" stop-color="#38BDF8" stop-opacity="{t['glow_opacity']}"/>
      <stop offset="60%" stop-color="#2563EB" stop-opacity="0.08"/>
      <stop offset="100%" stop-color="#0F172A" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="ws-sky" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#0F2A56"/>
      <stop offset="52%" stop-color="#1E4B8A"/>
      <stop offset="100%" stop-color="#3B82B8"/>
    </linearGradient>
    <linearGradient id="ws-m1" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#3B82F6"/>
      <stop offset="100%" stop-color="#1D4ED8"/>
    </linearGradient>
    <linearGradient id="ws-m2" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#1E3A8A"/>
      <stop offset="100%" stop-color="#0F1F4D"/>
    </linearGradient>
    <linearGradient id="ws-lake" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#1E3A5F"/>
      <stop offset="100%" stop-color="#0B1326"/>
    </linearGradient>
    <linearGradient id="ws-accent" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0%" stop-color="{t['accent']}"/>
      <stop offset="100%" stop-color="{t['accent2']}"/>
    </linearGradient>
    <clipPath id="ws-win-clip">
      <rect x="518" y="42" width="358" height="256" rx="14"/>
    </clipPath>
  </defs>

  <rect x="1" y="1" width="918" height="338" rx="20" fill="url(#ws-bg)" stroke="{t['border']}" stroke-width="1.5"/>
  <rect x="1" y="1" width="918" height="338" rx="20" fill="url(#ws-glow)"/>

  <!-- Left column -->
  <g font-family="{_esc(FONT_STACK)}">
    <!-- Version pill -->
    <rect x="44" y="42" width="166" height="28" rx="14" fill="{t['accent_soft']}" stroke="{t['accent_border']}" stroke-width="1"/>
    <circle cx="60" cy="56" r="4" fill="{t['green']}"/>
    <text x="72" y="61" font-size="12.5" font-weight="600" fill="{t['accent']}">{_esc(ver_pill)}</text>

    <!-- Title & Subtitle -->
    <text x="44" y="114" font-size="42" font-weight="800" fill="{t['text']}" letter-spacing="-0.6">WhiteSee</text>
    <text x="44" y="144" font-size="16" font-weight="500" fill="{t['sub']}">极简毛玻璃看图 · 实况照片 · 4K 60fps 硬件视频</text>

    <!-- Dynamic latest update highlight -->
    <rect x="44" y="164" width="430" height="34" rx="10" fill="{t['pill_bg']}" stroke="{t['card_border']}" stroke-width="1"/>
    <rect x="44" y="164" width="4" height="34" rx="2" fill="url(#ws-accent)"/>
    <text x="58" y="185" font-size="11.5" font-weight="600" fill="{t['text']}">{_esc(latest_pill)}</text>

    <!-- 2x2 Feature pills -->
    <rect x="44" y="216" width="208" height="32" rx="9" fill="{t['pill_bg']}" stroke="{t['card_border']}" stroke-width="1"/>
    <text x="58" y="236" font-size="12" font-weight="600" fill="{t['sub']}">◈ {_esc(img_vid_pill)}</text>

    <rect x="266" y="216" width="208" height="32" rx="9" fill="{t['pill_bg']}" stroke="{t['card_border']}" stroke-width="1"/>
    <text x="280" y="236" font-size="12" font-weight="600" fill="{t['sub']}">▸ D3D11 QRhi 零拷贝播放</text>

    <rect x="44" y="258" width="208" height="32" rx="9" fill="{t['pill_bg']}" stroke="{t['card_border']}" stroke-width="1"/>
    <text x="58" y="278" font-size="12" font-weight="600" fill="{t['sub']}">▤ 16 格高清进度条预览</text>

    <rect x="266" y="258" width="208" height="32" rx="9" fill="{t['pill_bg']}" stroke="{t['card_border']}" stroke-width="1"/>
    <text x="280" y="278" font-size="12" font-weight="600" fill="{t['sub']}">↻ 双端应用内检查与热更新</text>

    <!-- Platform line -->
    <text x="44" y="314" font-size="11.5" fill="{t['muted']}">macOS 15+ Universal (Swift / AppKit)  ·  Windows 10/11 x64 (PySide6 / Qt6)</text>
  </g>

  <!-- Right column: Stylized frameless frosted glass viewer -->
  <rect x="514" y="38" width="366" height="264" rx="16" fill="#020617" opacity="0.22"/>
  <rect x="518" y="42" width="358" height="256" rx="14" fill="url(#ws-sky)"/>

  <g clip-path="url(#ws-win-clip)">
    <!-- Scenic Blue Mountain card background -->
    <circle cx="806" cy="108" r="34" fill="#93C5FD" opacity="0.22"/>
    <circle cx="806" cy="108" r="18" fill="#E0F2FE" opacity="0.88"/>
    <path d="M518 206 L588 134 L646 184 L718 112 L796 176 L876 138 L876 238 L518 238 Z" fill="url(#ws-m1)" opacity="0.92"/>
    <path d="M518 214 L568 176 L628 208 L700 148 L768 198 L830 164 L876 196 L876 242 L518 242 Z" fill="url(#ws-m2)"/>
    <rect x="518" y="218" width="358" height="80" rx="14" fill="url(#ws-lake)"/>
    <rect x="518" y="218" width="358" height="24" fill="#1E3A5F"/>
    <line x1="560" y1="229" x2="640" y2="229" stroke="#60A5FA" stroke-width="1.5" opacity="0.32" stroke-linecap="round"/>
    <line x1="726" y1="234" x2="834" y2="234" stroke="#93C5FD" stroke-width="1.5" opacity="0.36" stroke-linecap="round"/>

    <!-- Top frosted titlebar -->
    <rect x="526" y="50" width="342" height="28" rx="9" fill="#0F172A" opacity="0.62" stroke="#FFFFFF" stroke-opacity="0.16" stroke-width="0.8"/>
    <circle cx="541" cy="64" r="4" fill="{t['dot_red']}"/>
    <circle cx="555" cy="64" r="4" fill="{t['dot_yellow']}"/>
    <circle cx="569" cy="64" r="4" fill="{t['dot_green']}"/>
    <text x="584" y="68" font-family="{_esc(FONT_STACK)}" font-size="10.5" fill="#E2E8F0">Alpine_Twilight.mp4 · 4K · 59.94fps</text>
    <rect x="810" y="56" width="48" height="16" rx="8" fill="#0284C7" opacity="0.88"/>
    <text x="834" y="67.5" text-anchor="middle" font-family="{_esc(FONT_STACK)}" font-size="8.8" font-weight="700" fill="#FFFFFF">D3D11</text>

    <!-- Floating preview popup above scrubber -->
    <rect x="668" y="160" width="76" height="50" rx="7" fill="#0F172A" opacity="0.9" stroke="#38BDF8" stroke-opacity="0.7" stroke-width="1"/>
    <rect x="673" y="165" width="66" height="28" rx="4" fill="url(#ws-sky)"/>
    <path d="M673 193 L690 178 L708 189 L724 173 L739 188 L739 193 Z" fill="#1D4ED8"/>
    <text x="706" y="204" text-anchor="middle" font-family="{_esc(FONT_STACK)}" font-size="8.5" font-weight="600" fill="#E0F2FE">00:01.84</text>

    <!-- 16-slot scrubber track -->
    <rect x="540" y="218" width="314" height="26" rx="7" fill="#0F172A" opacity="0.72" stroke="#FFFFFF" stroke-opacity="0.16" stroke-width="0.8"/>
    {"".join(
        f'<rect x="{546 + i * 19}" y="223" width="16" height="16" rx="2.5" fill="{col}" opacity="0.88"/>'
        for i, col in enumerate([
            "#1E3A8A", "#2563EB", "#0EA5E9", "#38BDF8",
            "#0284C7", "#0369A1", "#1D4ED8", "#3B82F6",
            "#0EA5E9", "#2563EB", "#1E40AF", "#0284C7",
            "#38BDF8", "#1D4ED8", "#0EA5E9", "#1E3A8A",
        ])
    )}
    <line x1="706" y1="217" x2="706" y2="245" stroke="#FFFFFF" stroke-width="2" stroke-linecap="round"/>

    <!-- Bottom frosted pill toolbar -->
    <rect x="580" y="253" width="234" height="32" rx="16" fill="#0F172A" opacity="0.76" stroke="#FFFFFF" stroke-opacity="0.18" stroke-width="0.8"/>
    <circle cx="604" cy="269" r="5" fill="#94A3B8"/>
    <circle cx="634" cy="269" r="5" fill="#CBD5E1"/>
    <rect x="656" y="261" width="24" height="16" rx="8" fill="#0284C7"/>
    <polygon points="665,265 665,273 672,269" fill="#FFFFFF"/>
    <circle cx="702" cy="269" r="5" fill="#CBD5E1"/>
    <circle cx="732" cy="269" r="5" fill="#94A3B8"/>
    <circle cx="762" cy="269" r="5" fill="#94A3B8"/>
    <circle cx="792" cy="269" r="5" fill="#38BDF8"/>
  </g>
  <!-- Crisp rounded bezel stroke drawn on top so corners never clip square -->
  <rect x="518" y="42" width="358" height="256" rx="14" fill="none" stroke="#334155" stroke-width="1.4"/>
</svg>
"""


def render_perf_svg(meta: RepoMeta, dark: bool) -> str:
    t = _theme(dark)
    # Bar scale: 0..65 fps mapped onto x=248..628 (width 380px) so right labels always keep wide margin.
    scale = 380.0 / 65.0
    x0 = 248
    old_fps = 51.0  # midpoint of measured 105-109 frames / 2.1s (50.0-51.9 fps)
    new_fps = 61.79
    x_60 = x0 + 60.0 * scale
    old_w = round(old_fps * scale, 1)
    new_w = round(new_fps * scale, 1)
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 920 292" width="920" height="292" role="img" aria-label="4K 59.94fps H.264 零拷贝硬件渲染性能对比">
  <defs>
    <linearGradient id="p-bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="{t['bg0']}"/>
      <stop offset="100%" stop-color="{t['bg1']}"/>
    </linearGradient>
    <linearGradient id="p-new" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0%" stop-color="#0284C7"/>
      <stop offset="55%" stop-color="#38BDF8"/>
      <stop offset="100%" stop-color="#34D399"/>
    </linearGradient>
  </defs>

  <rect x="1" y="1" width="918" height="290" rx="18" fill="url(#p-bg)" stroke="{t['border']}" stroke-width="1.5"/>

  <g font-family="{_esc(FONT_STACK)}">
    <text x="32" y="42" font-size="18" font-weight="700" fill="{t['text']}">4K 59.94fps H.264 High Profile 播放实测</text>
    <rect x="642" y="20" width="246" height="26" rx="13" fill="{t['accent_soft']}" stroke="{t['accent_border']}" stroke-width="1"/>
    <text x="765" y="38" text-anchor="middle" font-size="11.5" font-weight="600" fill="{t['accent']}">3840×2160 · 开启毛玻璃 · Windows</text>

    <!-- 60 fps reference line with generous clearance below header pill -->
    <line x1="{x_60:.1f}" y1="84" x2="{x_60:.1f}" y2="194" stroke="{t['green']}" stroke-width="1.4" stroke-dasharray="4,4" opacity="0.88"/>
    <text x="{x_60:.1f}" y="76" text-anchor="middle" font-size="10.5" font-weight="600" fill="{t['green']}">60 fps 满帧线</text>

    <!-- Row 1: v1.11.14 -->
    <text x="32" y="112" font-size="13.5" font-weight="700" fill="{t['sub']}">v1.11.14 · QVideoSink</text>
    <text x="32" y="130" font-size="11" fill="{t['muted']}">NoHandle · GPU→CPU 回读 33MB/帧</text>
    <rect x="{x0}" y="98" width="380" height="26" rx="7" fill="{t['track']}"/>
    <rect x="{x0}" y="98" width="{old_w}" height="26" rx="7" fill="{t['amber_bar']}" opacity="0.9"/>
    <text x="646" y="116" font-size="12.5" font-weight="700" fill="{t['amber']}">~50–52 fps（105–109帧/2.1s）</text>
    <text x="{x0}" y="138" font-size="10.5" fill="{t['muted']}">map avg 2.27ms  +  toImage avg 9.12ms（逐帧软件转换）</text>

    <!-- Row 2: v1.11.15 -->
    <text x="32" y="164" font-size="13.5" font-weight="700" fill="{t['text']}">v1.11.15 · QVideoWidget</text>
    <text x="32" y="182" font-size="11" fill="{t['accent']}">RhiTextureHandle · D3D11 零拷贝</text>
    <rect x="{x0}" y="150" width="380" height="26" rx="7" fill="{t['track']}"/>
    <rect x="{x0}" y="150" width="{new_w}" height="26" rx="7" fill="url(#p-new)"/>
    <text x="646" y="168" font-size="12.5" font-weight="700" fill="{t['green']}">61.79 fps（零丢帧）</text>
    <text x="{x0}" y="190" font-size="10.5" fill="{t['muted']}">显存直出呈现 · 播放期间零逐帧 CPU 转换（截帧/导出按需抓取）</text>

    <!-- Bottom 3 KPI Cards -->
    <rect x="32" y="214" width="276" height="54" rx="12" fill="{t['card']}" stroke="{t['card_border']}" stroke-width="1"/>
    <text x="50" y="236" font-size="11.5" fill="{t['muted']}">实测平均帧率（1.28s / 80帧窗口）</text>
    <text x="50" y="257" font-size="18" font-weight="800" fill="{t['green']}">61.79 fps</text>

    <rect x="322" y="214" width="276" height="54" rx="12" fill="{t['card']}" stroke="{t['card_border']}" stroke-width="1"/>
    <text x="340" y="236" font-size="11.5" fill="{t['muted']}">帧间隔稳定性（P50 / P95）</text>
    <text x="340" y="257" font-size="18" font-weight="800" fill="{t['accent']}">16.54 / 18.29 ms</text>

    <rect x="612" y="214" width="276" height="54" rx="12" fill="{t['card']}" stroke="{t['card_border']}" stroke-width="1"/>
    <text x="630" y="236" font-size="11.5" fill="{t['muted']}">&gt;28ms 严重迟到/掉帧次数</text>
    <text x="630" y="257" font-size="18" font-weight="800" fill="{t['text']}">0 次</text>
  </g>
</svg>
"""


def render_arch_svg(meta: RepoMeta, dark: bool) -> str:
    t = _theme(dark)
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 920 310" width="920" height="310" role="img" aria-label="WhiteSee 双端原生架构与自动发布同步管线">
  <defs>
    <linearGradient id="a-bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="{t['bg0']}"/>
      <stop offset="100%" stop-color="{t['bg1']}"/>
    </linearGradient>
    <marker id="a-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
      <path d="M 0 1 L 10 5 L 0 9 z" fill="{t['accent']}"/>
    </marker>
  </defs>

  <rect x="1" y="1" width="918" height="308" rx="18" fill="url(#a-bg)" stroke="{t['border']}" stroke-width="1.5"/>

  <g font-family="{_esc(FONT_STACK)}">
    <text x="32" y="40" font-size="18" font-weight="700" fill="{t['text']}">双端原生架构与文档自动同步管线</text>
    <text x="888" y="40" text-anchor="end" font-size="12" fill="{t['muted']}">单一事实源驱动 · {_esc(f'v{meta.version} (Build {meta.build})')}</text>

    <!-- Column 1: macOS -->
    <rect x="32" y="60" width="256" height="178" rx="14" fill="{t['card']}" stroke="{t['card_border']}" stroke-width="1.2"/>
    <rect x="46" y="60" width="228" height="3.5" rx="1.75" fill="#38BDF8"/>
    <text x="50" y="88" font-size="15" font-weight="700" fill="{t['text']}">macOS 原生端（macos/）</text>
    <text x="50" y="108" font-size="11.5" fill="{t['accent']}">Swift 5 · AppKit · SwiftUI</text>
    <line x1="50" y1="120" x2="270" y2="120" stroke="{t['grid']}" stroke-width="1"/>
    <text x="50" y="142" font-size="12" fill="{t['sub']}">• AVFoundation + Live Photo 配对</text>
    <text x="50" y="164" font-size="12" fill="{t['sub']}">• VideoCompatibilityBridge 兜底</text>
    <text x="50" y="186" font-size="12" fill="{t['sub']}">• 高通透毛玻璃与 Inspector 精修</text>
    <text x="50" y="208" font-size="12" fill="{t['sub']}">• Apple Silicon &amp; Intel Universal</text>

    <!-- Column 2: Windows -->
    <rect x="332" y="60" width="256" height="178" rx="14" fill="{t['card']}" stroke="{t['card_border']}" stroke-width="1.2"/>
    <rect x="346" y="60" width="228" height="3.5" rx="1.75" fill="#2563EB"/>
    <text x="350" y="88" font-size="15" font-weight="700" fill="{t['text']}">Windows 原生端（windows/）</text>
    <text x="350" y="108" font-size="11.5" fill="{t['accent2']}">Python 3.12 · PySide6 / Qt6</text>
    <line x1="350" y1="120" x2="570" y2="120" stroke="{t['grid']}" stroke-width="1"/>
    <text x="350" y="142" font-size="12" fill="{t['sub']}">• QVideoWidget D3D11 QRhi 零拷贝</text>
    <text x="350" y="164" font-size="12" fill="{t['sub']}">• PyAV 21 种格式兼容与缩略图</text>
    <text x="350" y="186" font-size="12" fill="{t['sub']}">• DWM Acrylic + 栏内模糊 + 裁剪</text>
    <text x="350" y="208" font-size="12" fill="{t['sub']}">• WinRT 离线 OCR · HKCU 无提权关联</text>

    <!-- Column 3: Auto-Sync & Release -->
    <rect x="632" y="60" width="256" height="178" rx="14" fill="{t['card']}" stroke="{t['card_border']}" stroke-width="1.2"/>
    <rect x="646" y="60" width="228" height="3.5" rx="1.75" fill="{t['green']}"/>
    <text x="650" y="88" font-size="15" font-weight="700" fill="{t['text']}">自动同步与发布流水线</text>
    <text x="650" y="108" font-size="11.5" fill="{t['green']}">GitHub Actions · CI / CD</text>
    <line x1="650" y1="120" x2="870" y2="120" stroke="{t['grid']}" stroke-width="1"/>
    <text x="650" y="142" font-size="12" fill="{t['sub']}">1. CHANGELOG / Info.plist / __init__</text>
    <text x="650" y="164" font-size="12" fill="{t['sub']}">2. scripts/sync_readme.py 自动渲染</text>
    <text x="650" y="186" font-size="12" fill="{t['sub']}">3. README + 双主题 SVG 回写 main</text>
    <text x="650" y="208" font-size="12" fill="{t['sub']}">4. GitHub Releases + 应用内热更新</text>

    <!-- Arrows -->
    <line x1="290" y1="149" x2="328" y2="149" stroke="{t['accent']}" stroke-width="1.8" marker-start="url(#a-arrow)" marker-end="url(#a-arrow)"/>
    <line x1="590" y1="149" x2="628" y2="149" stroke="{t['accent']}" stroke-width="1.8" marker-end="url(#a-arrow)"/>

    <!-- Shared bottom bar -->
    <rect x="32" y="254" width="856" height="36" rx="10" fill="{t['accent_soft']}" stroke="{t['accent_border']}" stroke-width="1"/>
    <text x="460" y="277" text-anchor="middle" font-size="12.5" font-weight="600" fill="{t['text']}">唯一图标源 macos/Assets/WhiteSee-AppIcon.png  ·  双端统一 {_esc(f'{meta.image_count}+')} 图片与 {_esc(str(meta.video_count))} 种视频格式  ·  四资产 Release 自动校验</text>
  </g>
</svg>
"""


def build_badges_block(meta: RepoMeta) -> str:
    ver = meta.version
    build = meta.build
    v_enc = urllib.parse.quote(f"v{ver}", safe="")
    fmt_enc = urllib.parse.quote(f"{meta.image_count}+ img · {meta.video_count} vid", safe="")
    return "\n".join(
        [
            f'[![Version](https://img.shields.io/badge/version-{v_enc}-38BDF8?style=flat-square&labelColor=0F172A)](CHANGELOG.md)',
            f'[![Build](https://img.shields.io/badge/build-{build}-64748B?style=flat-square&labelColor=0F172A)](macos/Info.plist)',
            '[![Platforms](https://img.shields.io/badge/platform-macOS%2015%2B%20%7C%20Windows%2010%2F11-2563EB?style=flat-square&labelColor=0F172A)](#直接下载)',
            f'[![Formats](https://img.shields.io/badge/formats-{fmt_enc}-0EA5E9?style=flat-square&labelColor=0F172A)](#支持格式全清单)',
            '[![Video](https://img.shields.io/badge/4K60-D3D11%20QRhi%20Zero--Copy-10B981?style=flat-square&labelColor=0F172A)](#4k-60fps-零拷贝性能实测)',
            f'[![Releases](https://img.shields.io/github/downloads/{REPO_SLUG}/total?label=downloads&style=flat-square&color=F59E0B&labelColor=0F172A)](https://github.com/{REPO_SLUG}/releases)',
            '[![License](https://img.shields.io/badge/license-MIT-64748B?style=flat-square&labelColor=0F172A)](LICENSE)',
        ]
    )


def build_downloads_block(meta: RepoMeta) -> str:
    ver = meta.version
    tag = f"v{ver}"
    base = f"https://github.com/{REPO_SLUG}/releases/download/{tag}"
    return "\n".join(
        [
            "<table>",
            "  <thead>",
            "    <tr>",
            '      <th align="left">系统平台</th>',
            '      <th align="left">系统要求</th>',
            f'      <th align="left">直接下载（当前最新 {tag}）</th>',
            "    </tr>",
            "  </thead>",
            "  <tbody>",
            "    <tr>",
            "      <td><strong>Windows</strong></td>",
            "      <td>Windows 10 / 11 (x64)</td>",
            "      <td>",
            f'        <a href="{base}/WhiteSee-{ver}-Windows-x64-Setup.exe"><img src="https://img.shields.io/badge/Setup-x64-2B7DA3?style=flat-square&labelColor=0F172A&logo={WIN_LOGO_DATA_URI}" height="26" alt="Windows Setup x64"></a>&nbsp;',
            f'        <a href="{base}/WhiteSee-{ver}-Windows-x64-Portable.zip"><img src="https://img.shields.io/badge/Portable-x64-559EC4?style=flat-square&labelColor=0F172A&logo={WIN_LOGO_DATA_URI}" height="26" alt="Windows Portable x64"></a>',
            "      </td>",
            "    </tr>",
            "    <tr>",
            "      <td><strong>macOS</strong></td>",
            "      <td>macOS 15+ (Apple Silicon &amp; Intel)</td>",
            "      <td>",
            f'        <a href="{base}/WhiteSee-{ver}-macOS-Universal.dmg"><img src="https://img.shields.io/badge/DMG-Universal-111827?style=flat-square&labelColor=0F172A&logo=apple&logoColor=white" height="26" alt="macOS DMG"></a>&nbsp;',
            f'        <a href="{base}/WhiteSee-{ver}-macOS-Universal.pkg"><img src="https://img.shields.io/badge/PKG-Universal-0A84FF?style=flat-square&labelColor=0F172A&logo=apple&logoColor=white" height="26" alt="macOS PKG"></a>',
            "      </td>",
            "    </tr>",
            "  </tbody>",
            "</table>",
        ]
    )


def build_whats_new_block(meta: RepoMeta) -> str:
    latest = meta.latest
    parts = [
        f"### {latest.tag}（当前版本 · Build {meta.build}）",
        "",
        latest.body,
    ]
    recent = meta.releases[1:5]
    if recent:
        parts.extend(
            [
                "",
                "<details>",
                f"<summary>展开查看近 {len(recent)} 个版本更新记录（完整日志见 CHANGELOG.md）</summary>",
                "",
            ]
        )
        for rel in recent:
            parts.extend([f"#### {rel.tag}", "", rel.body, ""])
        parts.extend(
            [
                f"→ [查看完整更新日志 CHANGELOG.md](CHANGELOG.md) · [前往全部 Releases](https://github.com/{REPO_SLUG}/releases)",
                "</details>",
            ]
        )
    return "\n".join(parts)


def _fmt_exts(exts: list[str]) -> str:
    return " · ".join(f"`{e.lstrip('.').upper()}`" for e in exts)


def build_formats_block(meta: RepoMeta) -> str:
    return "\n".join(
        [
            f"> 由 `scripts/sync_readme.py` 自动从 `windows/picview/core/folder_scanner.py` 提取：**共 {meta.image_count} 种图片扩展名 + {meta.video_count} 种视频扩展名**（另支持 Apple 配对实况 `HEIC/JPG + MOV` 与动图）。",
            "",
            "| 分类 | 数量 | 支持扩展名 |",
            "| :--- | :---: | :--- |",
            f"| 常见位图与动画 | {len(meta.standard_exts)} | {_fmt_exts(meta.standard_exts)} |",
            f"| 矢量图形 | {len(meta.vector_exts)} | {_fmt_exts(meta.vector_exts)} |",
            f"| 高效 HDR 图片 | {len(meta.heif_exts)} | {_fmt_exts(meta.heif_exts)} |",
            f"| 设计源文件 | {len(meta.psd_exts)} | {_fmt_exts(meta.psd_exts)} |",
            f"| 相机 RAW | {len(meta.raw_exts)} | {_fmt_exts(meta.raw_exts)} |",
            f"| 主流与兼容视频 | {len(meta.video_exts)} | {_fmt_exts(meta.video_exts)} |",
        ]
    )


def build_release_cmd_block(meta: RepoMeta) -> str:
    tag = f"v{meta.version}"
    return "\n".join(
        [
            "```sh",
            f"git tag {tag}",
            f"git push origin {tag}",
            "```",
        ]
    )


def _replace_marker(text: str, name: str, payload: str) -> str:
    pattern = re.compile(
        rf"(<!--\s*AUTO:{re.escape(name)}:START\s*-->)(.*?)(<!--\s*AUTO:{re.escape(name)}:END\s*-->)",
        re.S,
    )
    if not pattern.search(text):
        raise ValueError(f"Missing README marker block: AUTO:{name}:START/END")
    return pattern.sub(lambda m: f"{m.group(1)}\n{payload}\n{m.group(3)}", text, count=1)


def sync(root: Path, check_only: bool = False) -> list[str]:
    meta = load_repo_meta(root)
    assets_dir = root / "docs" / "assets"
    outputs: dict[Path, str] = {
        assets_dir / "hero-dark.svg": render_hero_svg(meta, dark=True),
        assets_dir / "hero-light.svg": render_hero_svg(meta, dark=False),
        assets_dir / "perf-dark.svg": render_perf_svg(meta, dark=True),
        assets_dir / "perf-light.svg": render_perf_svg(meta, dark=False),
        assets_dir / "architecture-dark.svg": render_arch_svg(meta, dark=True),
        assets_dir / "architecture-light.svg": render_arch_svg(meta, dark=False),
    }

    readme_path = root / "README.md"
    readme = readme_path.read_text(encoding="utf-8").replace("\r\n", "\n")
    readme = _replace_marker(readme, "BADGES", build_badges_block(meta))
    readme = _replace_marker(readme, "DOWNLOADS", build_downloads_block(meta))
    readme = _replace_marker(readme, "WHATS_NEW", build_whats_new_block(meta))
    readme = _replace_marker(readme, "FORMATS", build_formats_block(meta))
    readme = _replace_marker(readme, "RELEASE_CMD", build_release_cmd_block(meta))
    outputs[readme_path] = readme

    win_readme_path = root / "windows" / "README.md"
    if win_readme_path.exists():
        win_readme = win_readme_path.read_text(encoding="utf-8").replace("\r\n", "\n")
        win_readme_new = re.sub(
            r"^# WhiteSee for Windows \(v[^)]+\)",
            f"# WhiteSee for Windows (v{meta.version})",
            win_readme,
            count=1,
            flags=re.M,
        )
        outputs[win_readme_path] = win_readme_new

    changed: list[str] = []
    for path, content in outputs.items():
        old = path.read_text(encoding="utf-8").replace("\r\n", "\n") if path.exists() else None
        if old != content:
            rel = str(path.relative_to(root)).replace("\\", "/")
            changed.append(rel)
            if not check_only:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(content, encoding="utf-8", newline="\n")
    return changed


def main() -> int:
    parser = argparse.ArgumentParser(description="Auto-sync WhiteSee README and dual-theme SVG banners.")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent, help="Repository root.")
    parser.add_argument("--check", action="store_true", help="Exit 1 if any generated file differs from disk.")
    args = parser.parse_args()

    changed = sync(args.root.resolve(), check_only=args.check)
    if args.check:
        if changed:
            print("OUT_OF_DATE:", ", ".join(changed))
            return 1
        print("SYNC_OK: all README markers and SVGs are up to date.")
        return 0
    if changed:
        print("UPDATED:", ", ".join(changed))
    else:
        print("NO_CHANGES: already up to date.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
