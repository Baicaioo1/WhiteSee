"""GitHub Releases update checker, cached & accelerated downloader, and safe in-place relauncher."""

from __future__ import annotations

import concurrent.futures
import hashlib
import html
import json
import os
import queue
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

GITHUB_REPO = "Baicaioo1/WhiteSee"
API_LATEST_URL = f"https://api.github.com/repos/{GITHUB_REPO}/releases/latest"
WEB_LATEST_URL = f"https://github.com/{GITHUB_REPO}/releases/latest"
CACHE_META_NAME = "cache_meta.json"
PENDING_UPDATED_NAME = "pending_updated.json"
MIRROR_PREFIXES: tuple[tuple[str, str], ...] = (
    ("加速节点 HK", "https://hk.gh-proxy.org/"),
    ("加速节点 1", "https://gh-proxy.org/"),
    ("加速节点 2", "https://ghproxy.net/"),
)

CURRENT_RELEASE_NOTES = (
    "• 同步双端版本至 v1.11.28，统一加固更新器与发布校验清单。\n"
    "• 修复 macOS 双视频 A/B 对比互换崩溃与预读取消阻塞；双端更新器改为失败封闭 SHA-256 校验并支持 prerelease semver；优化流式 Motion Photo、512 MB 缓存淘汰、FFmpeg 即时取消与 Windows 256 MB 图像缓存。"
)


@dataclass
class UpdateInfo:
    version: str
    tag: str
    notes: str
    html_url: str
    setup_url: str
    portable_url: str
    is_newer: bool = True
    setup_size: int = 0
    setup_sha256: str = ""
    portable_size: int = 0
    portable_sha256: str = ""


def parse_semver(tag: str) -> tuple[tuple[int, ...], tuple[str, ...]]:
    """Parse semver tag into (core_ints, prerelease_parts), ignoring +build metadata."""
    s = (tag or "").strip().lstrip("vV")
    if "+" in s:
        s = s.split("+", 1)[0]
    if "-" in s:
        core_str, pre_str = s.split("-", 1)
    else:
        core_str, pre_str = s, ""
    core = tuple(int(x) for x in re.findall(r"\d+", core_str)) or (0,)
    pre = tuple(p.lower() for p in pre_str.split(".") if p) if pre_str else ()
    return core, pre


def parse_version(tag: str) -> tuple[int, ...]:
    """Parse 'v1.11.0' or '1.11.0' core numeric tuple (use is_newer_version for prerelease semantics)."""
    return parse_semver(tag)[0]


def compare_versions(a: str, b: str) -> int:
    """Return -1 if a < b, 0 if equal, 1 if a > b with semver prerelease ordering."""
    ca, pa = parse_semver(a)
    cb, pb = parse_semver(b)
    n = max(len(ca), len(cb))
    for i in range(n):
        va = ca[i] if i < len(ca) else 0
        vb = cb[i] if i < len(cb) else 0
        if va != vb:
            return 1 if va > vb else -1
    if bool(pa) != bool(pb):
        return -1 if pa else 1  # prerelease < release
    pn = max(len(pa), len(pb))
    for i in range(pn):
        if i >= len(pa):
            return -1
        if i >= len(pb):
            return 1
        xa, xb = pa[i], pb[i]
        if xa == xb:
            continue
        ia, ib = xa.isdigit(), xb.isdigit()
        if ia and ib:
            return 1 if int(xa) > int(xb) else -1
        if ia != ib:
            return -1 if ia else 1
        return 1 if xa > xb else -1
    return 0


def is_newer_version(remote: str, current: str) -> bool:
    return compare_versions(remote, current) > 0


def _parse_sha256_digest(raw: object) -> str:
    s = str(raw or "").strip().lower()
    if s.startswith("sha256:"):
        s = s[7:].strip()
    return s if re.fullmatch(r"[0-9a-f]{64}", s) else ""


def parse_sha256_manifest(text: str, asset_name: str) -> str:
    """Extract a 64-hex SHA-256 digest matching `asset_name` from SHA256SUMS.txt content."""
    target = (asset_name or "").strip().lower()
    if not target or not text:
        return ""
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) != 2:
            continue
        digest = _parse_sha256_digest(parts[0])
        name = parts[1].strip().lstrip("*").lower()
        if digest and name == target:
            return digest
    return ""


def _fetch_sha256_sums(tag: str, timeout: float = 8.0) -> str:
    safe_tag = (tag or "").strip()
    if not safe_tag:
        return ""
    sums_url = f"https://github.com/{GITHUB_REPO}/releases/download/{safe_tag}/SHA256SUMS.txt"
    try:
        req = urllib.request.Request(sums_url, headers={"User-Agent": "WhiteSee-Updater"})
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            if getattr(resp, "status", 200) != 200:
                return ""
            return resp.read(65_536).decode("utf-8", errors="ignore")
    except Exception:
        return ""


def _format_changelog_lines(text: str) -> str:
    lines: list[str] = []
    for raw in text.replace("\r\n", "\n").split("\n"):
        line = raw.strip()
        if not line:
            if lines and lines[-1] != "":
                lines.append("")
            continue
        if any(
            skip in line
            for skip in (
                "Download based on your OS",
                "选择对应系统直接下载",
                "Windows Setup x64",
                "Windows Portable x64",
                "macOS DMG",
                "macOS PKG",
            )
        ):
            break
        line = re.sub(r"^#{1,6}\s+", "", line)
        line = re.sub(r"\*\*(.*?)\*\*", r"\1", line)
        line = re.sub(r"^\s*[-*+]\s+", "• ", line)
        lines.append(line)
    while lines and not lines[-1]:
        lines.pop()
    return "\n".join(lines).strip()


def extract_clean_release_notes(raw_body: str, tag: str = "") -> str:
    """Extract clean changelog notes from GitHub Release markdown or web HTML."""
    raw = (raw_body or "").strip()
    if raw:
        m = re.search(
            r"<!--\s*WHITESEE_CHANGELOG_START\s*-->(.*?)<!--\s*WHITESEE_CHANGELOG_END\s*-->",
            raw,
            re.S | re.I,
        )
        if m:
            cleaned = _format_changelog_lines(html.unescape(re.sub(r"<[^>]+>", "", m.group(1))))
            if cleaned:
                return cleaned

        no_table = re.sub(r"<table[\s\S]*?</table>", "\n", raw, flags=re.I)
        with_breaks = re.sub(r"(?i)<br\s*/?>|</li>|</p>|</h[1-6]>", "\n", no_table)
        with_bullets = re.sub(r"(?i)<li[^>]*>", "• ", with_breaks)
        plain = html.unescape(re.sub(r"<[^>]+>", "", with_bullets))
        sec = re.search(r"(?:本次更新内容[^\n]*\n)([\s\S]+)", plain)
        candidate = sec.group(1) if sec else plain
        cleaned = _format_changelog_lines(candidate)
        if cleaned:
            return cleaned

    return f"WhiteSee {tag} 更新已发布。" if tag else "当前版本更新已发布。"


def _fallback_asset_urls(tag: str) -> tuple[str, str]:
    ver = tag.lstrip("vV")
    base = f"https://github.com/{GITHUB_REPO}/releases/download/{tag}"
    return (
        f"{base}/WhiteSee-{ver}-Windows-x64-Setup.exe",
        f"{base}/WhiteSee-{ver}-Windows-x64-Portable.zip",
    )


def _check_via_web_redirect(current_version: str, timeout: float) -> UpdateInfo | None:
    req = urllib.request.Request(WEB_LATEST_URL, headers={"User-Agent": "WhiteSee-Updater"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        final_url = resp.geturl()
        body_html = resp.read(256_000).decode("utf-8", errors="ignore")
    m = re.search(r"/releases/tag/([^/?#]+)", final_url)
    if not m:
        return None
    tag = m.group(1)
    ver = tag.lstrip("vV")
    setup_url, portable_url = _fallback_asset_urls(tag)
    frag_m = re.search(
        r'<div[^>]*class="[^"]*markdown-body[^"]*"[^>]*>([\s\S]*?)(?:<h[1-6][^>]*>\s*(?:Download based on your OS|安装说明)|</div>\s*</div>)',
        body_html,
        re.I,
    )
    raw_notes = frag_m.group(1) if frag_m else ""
    notes = extract_clean_release_notes(raw_notes, tag=tag)
    sums_text = _fetch_sha256_sums(tag, timeout=timeout)
    return UpdateInfo(
        version=ver,
        tag=tag,
        notes=notes,
        html_url=final_url,
        setup_url=setup_url,
        portable_url=portable_url,
        is_newer=is_newer_version(ver, current_version),
        setup_sha256=parse_sha256_manifest(sums_text, setup_url.rsplit("/", 1)[-1]),
        portable_sha256=parse_sha256_manifest(sums_text, portable_url.rsplit("/", 1)[-1]),
    )


def fetch_latest_release(current_version: str, timeout: float = 8.0) -> UpdateInfo | None:
    """Fetch latest GitHub Release info (including asset size and SHA-256 digest when available)."""
    info: UpdateInfo | None = None
    try:
        req = urllib.request.Request(
            API_LATEST_URL,
            headers={
                "Accept": "application/vnd.github+json",
                "User-Agent": f"WhiteSee/{current_version}",
            },
        )
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            payload = json.loads(resp.read().decode("utf-8", errors="ignore"))
        tag = str(payload.get("tag_name") or "").strip()
        if tag:
            ver = tag.lstrip("vV")
            setup_url, portable_url = _fallback_asset_urls(tag)
            setup_size = 0
            setup_sha256 = ""
            portable_size = 0
            portable_sha256 = ""
            for asset in payload.get("assets") or []:
                name = str(asset.get("name") or "")
                dl = str(asset.get("browser_download_url") or "")
                size = int(asset.get("size") or 0)
                sha = _parse_sha256_digest(asset.get("digest"))
                low = name.lower()
                if low.endswith(".exe") and "setup" in low:
                    setup_url = dl or setup_url
                    setup_size = size
                    setup_sha256 = sha
                elif low.endswith(".zip") and "portable" in low:
                    portable_url = dl or portable_url
                    portable_size = size
                    portable_sha256 = sha
            if not setup_sha256 or not portable_sha256:
                sums_text = _fetch_sha256_sums(tag, timeout=timeout)
                if sums_text:
                    if not setup_sha256:
                        setup_sha256 = parse_sha256_manifest(sums_text, setup_url.rsplit("/", 1)[-1])
                    if not portable_sha256:
                        portable_sha256 = parse_sha256_manifest(sums_text, portable_url.rsplit("/", 1)[-1])
            raw_body = str(payload.get("body") or "")
            info = UpdateInfo(
                version=ver,
                tag=tag,
                notes=extract_clean_release_notes(raw_body, tag=tag),
                html_url=str(payload.get("html_url") or f"https://github.com/{GITHUB_REPO}/releases/tag/{tag}"),
                setup_url=setup_url,
                portable_url=portable_url,
                is_newer=is_newer_version(ver, current_version),
                setup_size=setup_size,
                setup_sha256=setup_sha256,
                portable_size=portable_size,
                portable_sha256=portable_sha256,
            )
    except Exception:
        info = _check_via_web_redirect(current_version, timeout)

    return info


def check_for_updates(current_version: str, timeout: float = 8.0) -> UpdateInfo | None:
    """Query latest GitHub Release and return UpdateInfo only if remote version > current_version."""
    info = fetch_latest_release(current_version, timeout=timeout)
    if info is not None and info.is_newer:
        return info
    return None


def is_installed_setup() -> bool:
    """Return True when running from Inno Setup installed WhiteSee.exe."""
    if not getattr(sys, "frozen", False):
        return False
    app_dir = Path(sys.executable).resolve().parent
    return (app_dir / "unins000.exe").exists() or (app_dir / "unins001.exe").exists()


def preferred_download_asset(info: UpdateInfo) -> tuple[str, bool, int, str]:
    """Return (download_url, is_setup_installer, expected_size, expected_sha256)."""
    if getattr(sys, "frozen", False) and not is_installed_setup():
        return info.portable_url, False, info.portable_size, info.portable_sha256
    return info.setup_url, True, info.setup_size, info.setup_sha256


def preferred_download_url(info: UpdateInfo) -> tuple[str, bool]:
    """Return (download_url, is_setup_installer)."""
    url, is_setup, _size, _sha = preferred_download_asset(info)
    return url, is_setup


def get_update_temp_dir() -> Path:
    """Return a clean ephemeral staging folder for installer helper scripts and extraction."""
    d = Path(tempfile.gettempdir()) / "WhiteSeeUpdate"
    d.mkdir(parents=True, exist_ok=True)
    return d


def get_update_cache_dir(cache_dir: Path | None = None) -> Path:
    """Return persistent update package cache directory surviving interrupted installs and reboots."""
    if cache_dir is not None:
        cache_dir.mkdir(parents=True, exist_ok=True)
        return cache_dir
    base_raw = os.environ.get("LOCALAPPDATA") or os.environ.get("APPDATA")
    d = (Path(base_raw) / "WhiteSee" / "UpdateCache") if base_raw else (Path(tempfile.gettempdir()) / "WhiteSeeUpdateCache")
    d.mkdir(parents=True, exist_ok=True)
    return d


def compute_file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fp:
        while True:
            chunk = fp.read(262144)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def _verify_package_header(path: Path, is_setup: bool) -> bool:
    try:
        if is_setup:
            with open(path, "rb") as fp:
                return fp.read(2) == b"MZ"
        with zipfile.ZipFile(path, "r") as zf:
            return any(Path(name).name.lower() == "whitesee.exe" for name in zf.namelist())
    except Exception:
        return False


def _read_cache_meta(cache_dir: Path) -> dict | None:
    meta_path = cache_dir / CACHE_META_NAME
    if not meta_path.is_file():
        return None
    try:
        data = json.loads(meta_path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else None
    except Exception:
        return None


def _write_cache_meta(cache_dir: Path, version: str, asset_name: str, size: int, sha256: str) -> None:
    meta_path = cache_dir / CACHE_META_NAME
    tmp = cache_dir / (CACHE_META_NAME + ".tmp")
    payload = {
        "version": version,
        "asset_name": asset_name,
        "size": int(size),
        "sha256": sha256.lower(),
    }
    tmp.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(tmp, meta_path)


def find_cached_package(
    version: str,
    asset_name: str,
    is_setup: bool,
    expected_size: int = 0,
    expected_sha256: str = "",
    cache_dir: Path | None = None,
) -> Path | None:
    """Return verified cached installer path if version/size/SHA-256/header all match."""
    cdir = get_update_cache_dir(cache_dir)
    meta = _read_cache_meta(cdir)
    if not meta:
        return None
    if str(meta.get("version") or "") != version or str(meta.get("asset_name") or "") != asset_name:
        return None
    dest = cdir / asset_name
    if not dest.is_file():
        return None
    try:
        actual_size = dest.stat().st_size
    except OSError:
        return None
    meta_size = int(meta.get("size") or 0)
    if actual_size <= 0 or actual_size != meta_size:
        return None
    if expected_size > 0 and actual_size != expected_size:
        return None
    meta_sha = _parse_sha256_digest(meta.get("sha256"))
    exp_sha = _parse_sha256_digest(expected_sha256)
    # Fail closed: never reuse a cached installer without an authoritative expected SHA-256.
    if not exp_sha or not meta_sha or meta_sha != exp_sha:
        return None
    try:
        actual_sha = compute_file_sha256(dest)
    except OSError:
        return None
    if actual_sha != meta_sha or actual_sha != exp_sha:
        return None
    if not _verify_package_header(dest, is_setup):
        return None
    return dest


def cleanup_obsolete_cache(
    keep_version: str | None = None,
    current_version: str | None = None,
    cache_dir: Path | None = None,
) -> int:
    """Remove obsolete cached installers, leftover .part files, and stale metadata."""
    cdir = get_update_cache_dir(cache_dir)
    meta = _read_cache_meta(cdir)
    meta_ver = str(meta.get("version") or "") if meta else ""
    meta_asset = str(meta.get("asset_name") or "") if meta else ""

    keep_names: set[str] = set()
    if keep_version:
        keep_names.add(PENDING_UPDATED_NAME)
        if meta_ver == keep_version and meta_asset:
            keep_names.update({meta_asset, meta_asset + ".part", CACHE_META_NAME})
        ver_prefix = f"WhiteSee-{keep_version}-"
    elif current_version:
        if meta_ver and is_newer_version(meta_ver, current_version) and meta_asset:
            keep_names.update({meta_asset, meta_asset + ".part", CACHE_META_NAME})
        ver_prefix = ""
    else:
        return 0

    removed = 0
    for entry in list(cdir.iterdir()):
        name = entry.name
        if name in keep_names:
            continue
        if keep_version and not meta and name.startswith(ver_prefix) and name.endswith(".part"):
            continue
        try:
            if entry.is_dir():
                shutil.rmtree(entry, ignore_errors=True)
            else:
                entry.unlink(missing_ok=True)
            removed += 1
        except OSError:
            pass
    return removed


def _valid_probe_bytes(data: bytes, is_setup: bool) -> bool:
    if not data:
        return False
    head = data.lstrip()[:16].lower()
    if head.startswith((b"<!doctype", b"<html")):
        return False
    return data.startswith(b"MZ") if is_setup else data.startswith(b"PK")


def _parse_content_range_total(header_val: str) -> int:
    if "/" not in (header_val or ""):
        return 0
    total_str = header_val.rsplit("/", 1)[-1].strip()
    return int(total_str) if total_str.isdigit() else 0


def _build_routes(url: str, expected_sha256: str) -> list[tuple[str, str]]:
    """Build candidate download routes; public mirrors are enabled ONLY with authoritative SHA-256."""
    routes: list[tuple[str, str]] = [("GitHub 直连", url)]
    if _parse_sha256_digest(expected_sha256):
        routes.extend((label, f"{prefix}{url}") for label, prefix in MIRROR_PREFIXES)
    return routes


def _probe_route(label: str, route_url: str, is_setup: bool, expected_size: int, timeout: float) -> tuple[str, str, int, bool]:
    req = urllib.request.Request(
        route_url,
        headers={"User-Agent": "WhiteSee-Updater", "Range": "bytes=0-65535"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        status = getattr(resp, "status", 200)
        if status not in (200, 206):
            raise ValueError(f"HTTP {status}")
        data = resp.read(65536)
        if not _valid_probe_bytes(data, is_setup):
            raise ValueError("invalid payload header")
        accepts_range = status == 206 or "bytes" in (resp.headers.get("Accept-Ranges") or "").lower()
        total = _parse_content_range_total(resp.headers.get("Content-Range") or "")
        if total <= 0 and status == 200:
            total = int(resp.headers.get("Content-Length") or 0)
        if expected_size > 0 and total > 0 and total != expected_size:
            raise ValueError("size mismatch")
        return label, resp.geturl(), total, accepts_range


def _probe_fastest_routes(
    routes: list[tuple[str, str]],
    is_setup: bool,
    expected_size: int,
    probe_timeout: float = 5.0,
) -> list[tuple[str, str, int, bool]]:
    """Race candidate routes concurrently without blocking on slow/hanging losers."""
    if len(routes) <= 1:
        label, u = routes[0]
        return [(label, u, expected_size, True)]

    winner: tuple[str, str, int, bool] | None = None
    winner_event = threading.Event()
    res_lock = threading.Lock()
    done_count = [0]

    def _run_probe(label: str, u: str) -> None:
        nonlocal winner
        try:
            res = _probe_route(label, u, is_setup, expected_size, probe_timeout)
            with res_lock:
                if winner is None:
                    winner = res
                    winner_event.set()
        except Exception:
            pass
        finally:
            with res_lock:
                done_count[0] += 1
                if done_count[0] >= len(routes):
                    winner_event.set()

    for label, u in routes:
        threading.Thread(target=_run_probe, args=(label, u), daemon=True).start()
    winner_event.wait(timeout=probe_timeout + 1.0)

    ordered: list[tuple[str, str, int, bool]] = []
    seen_labels: set[str] = set()
    if winner is not None:
        ordered.append(winner)
        seen_labels.add(winner[0])
    # Always append remaining routes as fallbacks, guaranteeing GitHub Direct is included.
    for label, u in routes:
        if label not in seen_labels:
            ordered.append((label, u, expected_size, True))
    return ordered


def _content_range_matches_start(header_val: str, expected_start: int) -> bool:
    m = re.match(r"^\s*bytes\s+(\d+)-(\d+|\*)/(\d+|\*)\s*$", header_val or "", re.I)
    return bool(m and int(m.group(1)) == expected_start)


def _download_parallel_ranges(
    url: str,
    tmp_path: Path,
    total: int,
    route_label: str,
    progress_emit: Callable[[int, int, float, str], None],
    cancel_check: Callable[[], bool] | None,
    timeout: float,
    workers: int = 4,
    chunk_size: int = 2 * 1024 * 1024,
) -> None:
    q: queue.Queue[tuple[int, int]] = queue.Queue()
    for start in range(0, total, chunk_size):
        q.put((start, min(total - 1, start + chunk_size - 1)))

    with open(tmp_path, "wb") as fp:
        fp.truncate(total)

    file_lock = threading.Lock()
    prog_lock = threading.Lock()
    stop_event = threading.Event()
    errors: list[Exception] = []
    state = {"done": 0, "last_emit": 0.0}
    t0 = time.monotonic()

    def _emit(force: bool = False) -> None:
        now = time.monotonic()
        with prog_lock:
            done_now = state["done"]
            if not force and (now - state["last_emit"]) < 0.12:
                return
            state["last_emit"] = now
        speed = done_now / max(0.05, now - t0)
        progress_emit(done_now, total, speed, route_label)

    wf = open(tmp_path, "r+b")
    try:
        def _worker() -> None:
            while not stop_event.is_set():
                if cancel_check and cancel_check():
                    stop_event.set()
                    errors.append(RuntimeError("已取消下载"))
                    return
                try:
                    start, end = q.get_nowait()
                except queue.Empty:
                    return
                expected_len = end - start + 1
                last_err: Exception | None = None
                for attempt in range(3):
                    if stop_event.is_set() or (cancel_check and cancel_check()):
                        stop_event.set()
                        return
                    written_here = 0
                    try:
                        req = urllib.request.Request(
                            url,
                            headers={"User-Agent": "WhiteSee-Updater", "Range": f"bytes={start}-{end}"},
                        )
                        with urllib.request.urlopen(req, timeout=timeout) as resp:
                            if getattr(resp, "status", 0) != 206:
                                raise ValueError(f"分片请求返回异常状态 HTTP {getattr(resp, 'status', 0)}")
                            cr = resp.headers.get("Content-Range") or ""
                            if not _content_range_matches_start(cr, start):
                                raise ValueError(f"分片 Content-Range 起始偏移不匹配: {cr}")
                            pos = start
                            while True:
                                if stop_event.is_set() or (cancel_check and cancel_check()):
                                    stop_event.set()
                                    errors.append(RuntimeError("已取消下载"))
                                    return
                                block = resp.read(262144)
                                if not block:
                                    break
                                if written_here + len(block) > expected_len:
                                    raise ValueError("分片字节数超出预期")
                                with file_lock:
                                    wf.seek(pos)
                                    wf.write(block)
                                pos += len(block)
                                written_here += len(block)
                                with prog_lock:
                                    state["done"] += len(block)
                                _emit(False)
                        if written_here != expected_len:
                            raise ValueError(f"分片不完整 ({written_here}/{expected_len})")
                        last_err = None
                        break
                    except Exception as exc:
                        if written_here:
                            with prog_lock:
                                state["done"] = max(0, state["done"] - written_here)
                        last_err = exc
                        if attempt < 2:
                            time.sleep(0.35 * (attempt + 1))
                if last_err is not None:
                    stop_event.set()
                    errors.append(last_err)
                    return

        threads = [threading.Thread(target=_worker, daemon=True) for _ in range(min(workers, max(1, (total + chunk_size - 1) // chunk_size)))]
        for th in threads:
            th.start()
        for th in threads:
            th.join()
    finally:
        wf.close()

    if cancel_check and cancel_check():
        raise RuntimeError("已取消下载")
    if errors:
        raise errors[0]
    _emit(True)


def _download_single_stream(
    url: str,
    tmp_path: Path,
    expected_size: int,
    route_label: str,
    progress_emit: Callable[[int, int, float, str], None],
    cancel_check: Callable[[], bool] | None,
    timeout: float,
) -> None:
    existing = tmp_path.stat().st_size if tmp_path.exists() else 0
    if expected_size > 0 and existing >= expected_size:
        existing = 0
    headers = {"User-Agent": "WhiteSee-Updater"}
    if existing > 0:
        headers["Range"] = f"bytes={existing}-"
    req = urllib.request.Request(url, headers=headers)
    t0 = time.monotonic()
    last_emit = 0.0
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        status = getattr(resp, "status", 200)
        resuming = existing > 0 and status == 206
        if resuming:
            cr = resp.headers.get("Content-Range") or ""
            if not _content_range_matches_start(cr, existing):
                raise ValueError(f"续传 Content-Range 起始偏移不匹配: {cr}")
        else:
            existing = 0
        total = expected_size
        if status == 206:
            cr_total = _parse_content_range_total(resp.headers.get("Content-Range") or "")
            if cr_total > 0:
                total = cr_total
        elif status == 200:
            cl = int(resp.headers.get("Content-Length") or 0)
            if cl > 0:
                total = cl
        mode = "ab" if resuming else "wb"
        done = existing
        session_bytes = 0
        with open(tmp_path, mode) as fp:
            while True:
                if cancel_check and cancel_check():
                    raise RuntimeError("已取消下载")
                chunk = resp.read(262144)
                if not chunk:
                    break
                fp.write(chunk)
                done += len(chunk)
                session_bytes += len(chunk)
                now = time.monotonic()
                if (now - last_emit) >= 0.12:
                    last_emit = now
                    speed = session_bytes / max(0.05, now - t0)
                    progress_emit(done, total, speed, route_label)
        speed = session_bytes / max(0.05, time.monotonic() - t0)
        progress_emit(done, total, speed, route_label)


def download_file(
    url: str,
    dest: Path,
    progress_cb: Callable[[int, int], None] | None = None,
    cancel_check: Callable[[], bool] | None = None,
    timeout: float = 30.0,
    *,
    expected_size: int = 0,
    expected_sha256: str = "",
    is_setup: bool = True,
    speed_cb: Callable[[int, int, float, str], None] | None = None,
    status_cb: Callable[[str], None] | None = None,
    route_candidates: list[tuple[str, str]] | None = None,
) -> Path:
    """Download `url` to `dest` using route racing + 4-way parallel Range chunks with strict SHA-256 verification."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = dest.with_suffix(dest.suffix + ".part")
    exp_sha = _parse_sha256_digest(expected_sha256)
    if not exp_sha:
        raise ValueError("发布包缺少可信 SHA-256 校验值，已拒绝自动下载与安装。")

    def _emit(done: int, total: int, speed: float, route_label: str) -> None:
        if speed_cb:
            speed_cb(done, total, speed, route_label)
        elif progress_cb:
            progress_cb(done, total)

    routes = route_candidates if route_candidates is not None else _build_routes(url, exp_sha)
    if len(routes) > 1 and status_cb:
        status_cb("正在优选最快的 GitHub 下载通道…")
    ordered_routes = _probe_fastest_routes(routes, is_setup=is_setup, expected_size=expected_size)

    last_err: Exception | None = None
    for idx, (route_label, route_url, probed_total, accepts_range) in enumerate(ordered_routes):
        if cancel_check and cancel_check():
            raise RuntimeError("已取消下载")
        total = expected_size if expected_size > 0 else probed_total
        if status_cb:
            status_cb(f"正在通过「{route_label}」高速下载…")
        try:
            use_parallel = accepts_range and total >= 1_048_576
            if use_parallel:
                try:
                    _download_parallel_ranges(
                        route_url,
                        tmp_path,
                        total,
                        route_label,
                        _emit,
                        cancel_check,
                        timeout=timeout,
                    )
                except Exception as par_exc:
                    if cancel_check and cancel_check():
                        raise
                    tmp_path.unlink(missing_ok=True)
                    _download_single_stream(
                        route_url,
                        tmp_path,
                        total,
                        route_label,
                        _emit,
                        cancel_check,
                        timeout=timeout,
                    )
                    if status_cb and par_exc:
                        status_cb(f"已切换单连接通过「{route_label}」完成校验…")
            else:
                _download_single_stream(
                    route_url,
                    tmp_path,
                    total,
                    route_label,
                    _emit,
                    cancel_check,
                    timeout=timeout,
                )

            actual_size = tmp_path.stat().st_size
            if expected_size > 0 and actual_size != expected_size:
                raise ValueError(f"文件大小不匹配 ({actual_size}/{expected_size})")
            if not _verify_package_header(tmp_path, is_setup):
                raise ValueError("安装包文件头校验失败")
            actual_sha = compute_file_sha256(tmp_path)
            if actual_sha != exp_sha:
                raise ValueError("SHA-256 完整性校验失败")

            os.replace(tmp_path, dest)
            return dest
        except Exception as exc:
            last_err = exc
            if cancel_check and cancel_check():
                raise
            # Discard corrupt/incompatible partial file before switching to another route.
            tmp_path.unlink(missing_ok=True)
            if idx + 1 < len(ordered_routes) and status_cb:
                status_cb(f"「{route_label}」不可用或校验失败，正在自动切换备用通道…")

    raise RuntimeError(f"所有下载通道均失败：{last_err}")


def obtain_update_package(
    info: UpdateInfo,
    progress_cb: Callable[[int, int, float, str], None] | None = None,
    status_cb: Callable[[str], None] | None = None,
    cancel_check: Callable[[], bool] | None = None,
    cache_dir: Path | None = None,
    route_candidates: list[tuple[str, str]] | None = None,
    timeout: float = 30.0,
) -> tuple[Path, bool, bool]:
    """Clean old versions, reuse verified cached package when matching, or download fast & cache.

    Returns: (package_path, is_setup, from_cache).
    """
    url, is_setup, expected_size, expected_sha256 = preferred_download_asset(info)
    asset_name = url.rsplit("/", 1)[-1]
    cdir = get_update_cache_dir(cache_dir)

    cleanup_obsolete_cache(keep_version=info.version, cache_dir=cdir)

    cached = find_cached_package(
        info.version,
        asset_name,
        is_setup,
        expected_size=expected_size,
        expected_sha256=expected_sha256,
        cache_dir=cdir,
    )
    if cached is not None:
        sz = cached.stat().st_size
        if status_cb:
            status_cb("已命中本地缓存安装包，无需重新下载")
        if progress_cb:
            progress_cb(sz, sz, 0.0, "本地缓存")
        return cached, is_setup, True

    dest = cdir / asset_name
    out = download_file(
        url,
        dest,
        cancel_check=cancel_check,
        timeout=timeout,
        expected_size=expected_size,
        expected_sha256=expected_sha256,
        is_setup=is_setup,
        speed_cb=progress_cb,
        status_cb=status_cb,
        route_candidates=route_candidates,
    )
    final_size = out.stat().st_size
    final_sha = _parse_sha256_digest(expected_sha256) or compute_file_sha256(out)
    _write_cache_meta(cdir, info.version, asset_name, final_size, final_sha)
    return out, is_setup, False


def _ps_single_quote(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def prepare_portable_extract(zip_path: Path) -> Path:
    """Extract portable zip archive into staging dir and return root directory containing WhiteSee.exe."""
    stage = get_update_temp_dir() / "extracted"
    if stage.exists():
        shutil.rmtree(stage, ignore_errors=True)
    stage.mkdir(parents=True, exist_ok=True)

    with zipfile.ZipFile(zip_path, "r") as zf:
        zf.extractall(stage)

    src_root = stage
    entries = list(stage.iterdir())
    if len(entries) == 1 and entries[0].is_dir():
        src_root = entries[0]

    if not (src_root / "WhiteSee.exe").exists():
        for cand in stage.rglob("WhiteSee.exe"):
            src_root = cand.parent
            break
    if not (src_root / "WhiteSee.exe").exists():
        raise RuntimeError("更新包校验失败：未找到 WhiteSee.exe")
    return src_root


def _spawn_detached_ps1(ps1_path: Path) -> None:
    create_no_window = 0x08000000
    create_new_group = 0x00000200
    subprocess.Popen(
        [
            "powershell.exe",
            "-NoProfile",
            "-ExecutionPolicy",
            "Bypass",
            "-WindowStyle",
            "Hidden",
            "-File",
            str(ps1_path),
        ],
        creationflags=create_no_window | create_new_group,
        close_fds=True,
    )


def mark_pending_update_version(version: str, cache_dir: Path | None = None) -> None:
    """Persist target version flag so the relaunched upgraded app always shows the new version popup."""
    ver = str(version or "").strip().lstrip("vV")
    if not ver:
        return
    cdir = get_update_cache_dir(cache_dir)
    flag_path = cdir / PENDING_UPDATED_NAME
    tmp = cdir / (PENDING_UPDATED_NAME + ".tmp")
    tmp.write_text(json.dumps({"version": ver}, ensure_ascii=False), encoding="utf-8")
    os.replace(tmp, flag_path)


def consume_pending_update_version(current_version: str, cache_dir: Path | None = None) -> bool:
    """Consume pending update flag; return True once when running the newly upgraded version."""
    cdir = get_update_cache_dir(cache_dir)
    flag_path = cdir / PENDING_UPDATED_NAME
    if not flag_path.is_file():
        return False
    try:
        data = json.loads(flag_path.read_text(encoding="utf-8"))
        pending_ver = str(data.get("version") or "").strip().lstrip("vV")
    except Exception:
        pending_ver = ""
    try:
        flag_path.unlink(missing_ok=True)
    except OSError:
        pass
    if not pending_ver:
        return False
    return compare_versions(current_version, pending_ver) >= 0


def launch_update_install(
    downloaded_path: Path,
    is_setup: bool,
    prepared_dir: Path | None = None,
    target_version: str = "",
) -> tuple[bool, str]:
    """Apply downloaded update cleanly; preserve cached installer if install is interrupted or cancelled."""
    if sys.platform != "win32":
        return False, "仅支持 Windows 自动安装"

    if target_version:
        try:
            mark_pending_update_version(target_version, cache_dir=downloaded_path.parent)
        except Exception:
            pass

    stage_base = get_update_temp_dir()
    cache_meta = downloaded_path.parent / CACHE_META_NAME
    pid = os.getpid()

    if is_setup:
        if not getattr(sys, "frozen", False):
            flags = 0x00000008 | 0x00000200
            subprocess.Popen([str(downloaded_path)], creationflags=flags, close_fds=True)
            return False, "开发模式已为您启动安装向导（安装包已缓存在本地）"

        exe_path = Path(sys.executable).resolve()
        ps1_path = stage_base / "apply_setup_update.ps1"
        setup_q = _ps_single_quote(str(downloaded_path))
        meta_q = _ps_single_quote(str(cache_meta))
        exe_q = _ps_single_quote(str(exe_path))
        stage_q = _ps_single_quote(str(stage_base))
        ps_script = (
            f"Wait-Process -Id {pid} -Timeout 25 -ErrorAction SilentlyContinue\r\n"
            "Start-Sleep -Milliseconds 400\r\n"
            "$code = -1\r\n"
            "try {\r\n"
            f"    $p = Start-Process -FilePath {setup_q} -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/CLOSEAPPLICATIONS','/SP-' -Wait -PassThru\r\n"
            "    $code = $p.ExitCode\r\n"
            "} catch {\r\n"
            "    $code = -1\r\n"
            "}\r\n"
            "if ($code -eq 0) {\r\n"
            f"    Remove-Item -Path {setup_q} -Force -ErrorAction SilentlyContinue\r\n"
            f"    Remove-Item -Path {meta_q} -Force -ErrorAction SilentlyContinue\r\n"
            f"    if (Test-Path {exe_q}) {{ Start-Process -FilePath {exe_q} -ArgumentList '--just-updated' }}\r\n"
            f"    Remove-Item -Path {stage_q} -Recurse -Force -ErrorAction SilentlyContinue\r\n"
            "} else {\r\n"
            f"    Start-Process -FilePath {setup_q}\r\n"
            "}\r\n"
        )
        ps1_path.write_text(ps_script, encoding="utf-8-sig")
        _spawn_detached_ps1(ps1_path)
        return True, "正在后台静默安装并自动重启 WhiteSee…"

    if not getattr(sys, "frozen", False):
        subprocess.Popen(["explorer", "/select,", str(downloaded_path)])
        return False, f"开发模式请手动运行更新包：{downloaded_path}"

    app_dir = Path(sys.executable).resolve().parent
    exe_path = Path(sys.executable).resolve()
    src_root = prepared_dir if (prepared_dir is not None and prepared_dir.exists()) else prepare_portable_extract(downloaded_path)

    ps1_path = stage_base / "apply_portable_update.ps1"
    src_q = _ps_single_quote(str(src_root))
    dst_q = _ps_single_quote(str(app_dir))
    exe_q = _ps_single_quote(str(exe_path))
    zip_q = _ps_single_quote(str(downloaded_path))
    meta_q = _ps_single_quote(str(cache_meta))
    stage_q = _ps_single_quote(str(stage_base))
    ps_script = (
        f"Wait-Process -Id {pid} -Timeout 25 -ErrorAction SilentlyContinue\r\n"
        "Start-Sleep -Milliseconds 400\r\n"
        f"& robocopy {src_q} {dst_q} /MIR /XD .config /R:6 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null\r\n"
        "$rc = $LASTEXITCODE\r\n"
        "if ($rc -lt 8) {\r\n"
        f"    Remove-Item -Path {zip_q} -Force -ErrorAction SilentlyContinue\r\n"
        f"    Remove-Item -Path {meta_q} -Force -ErrorAction SilentlyContinue\r\n"
        f"    if (Test-Path {exe_q}) {{ Start-Process -FilePath {exe_q} -ArgumentList '--just-updated' }}\r\n"
        f"    Remove-Item -Path {stage_q} -Recurse -Force -ErrorAction SilentlyContinue\r\n"
        "} else {\r\n"
        f"    Start-Process explorer.exe -ArgumentList ('/select,' + {zip_q})\r\n"
        "}\r\n"
    )
    ps1_path.write_text(ps_script, encoding="utf-8-sig")
    _spawn_detached_ps1(ps1_path)
    return True, "正在自动替换更新文件并重启 WhiteSee…"
