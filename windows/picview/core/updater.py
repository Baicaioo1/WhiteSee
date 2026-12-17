"""GitHub Releases update checker, downloader with progress, and safe in-place relauncher."""

from __future__ import annotations

import html
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

GITHUB_REPO = "Baicaioo1/WhiteSee"
API_LATEST_URL = f"https://api.github.com/repos/{GITHUB_REPO}/releases/latest"
WEB_LATEST_URL = f"https://github.com/{GITHUB_REPO}/releases/latest"

CURRENT_RELEASE_NOTES = (
    "• macOS 文件夹实时同步：浏览期间往当前文件夹新增或删除图片/视频时自动同步刷新列表，不打断当前画面与视频播放。\n"
    "• macOS 苹果相册风格视频进度条：拖动时自动拉长加高胶片轨道便于精准操控，并在指针上方悬浮当前画面实时缩略图与帧号。\n"
    "• macOS 默认打开方式升级为「不同文件夹新建窗口」：同文件夹复用窗口，跨文件夹打开自动新建窗口（可在设置中切换）。\n"
    "• 修复 macOS 设置左侧栏偶发变灰无法点击的问题，并全面排查加固实况/视频/PDF/缓存/缩放防闪退隐患。\n"
    "• 新增专业视频详情信息（编码、分辨率等级、帧率、码率、色域/HDR/位深、音频流、拍摄设备与 GPS），修复视频右上角详情标题并严格区分各类媒体格式与功能。"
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


def parse_version(tag: str) -> tuple[int, ...]:
    """Parse 'v1.11.0' or '1.11.0' into a comparable tuple of ints."""
    nums = [int(x) for x in re.findall(r"\d+", tag or "")]
    return tuple(nums) if nums else (0,)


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
        # Prefer content following changelog heading if full release body was passed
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
    return UpdateInfo(
        version=ver,
        tag=tag,
        notes=notes,
        html_url=final_url,
        setup_url=setup_url,
        portable_url=portable_url,
        is_newer=parse_version(ver) > parse_version(current_version),
    )


def fetch_latest_release(current_version: str, timeout: float = 10.0) -> UpdateInfo | None:
    """Fetch latest GitHub Release info (even when remote <= current_version)."""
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
            for asset in payload.get("assets") or []:
                name = str(asset.get("name") or "")
                dl = str(asset.get("browser_download_url") or "")
                low = name.lower()
                if low.endswith(".exe") and "setup" in low:
                    setup_url = dl
                elif low.endswith(".zip") and "portable" in low:
                    portable_url = dl
            raw_body = str(payload.get("body") or "")
            info = UpdateInfo(
                version=ver,
                tag=tag,
                notes=extract_clean_release_notes(raw_body, tag=tag),
                html_url=str(payload.get("html_url") or f"https://github.com/{GITHUB_REPO}/releases/tag/{tag}"),
                setup_url=setup_url,
                portable_url=portable_url,
                is_newer=parse_version(ver) > parse_version(current_version),
            )
    except Exception:
        info = _check_via_web_redirect(current_version, timeout)

    return info


def check_for_updates(current_version: str, timeout: float = 10.0) -> UpdateInfo | None:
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


def preferred_download_url(info: UpdateInfo) -> tuple[str, bool]:
    """Return (download_url, is_setup_installer)."""
    if getattr(sys, "frozen", False) and not is_installed_setup():
        return info.portable_url, False
    return info.setup_url, True


def download_file(
    url: str,
    dest: Path,
    progress_cb: Callable[[int, int], None] | None = None,
    cancel_check: Callable[[], bool] | None = None,
    timeout: float = 30.0,
) -> Path:
    """Stream download `url` to `dest` with optional byte progress & cancellation."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = dest.with_suffix(dest.suffix + ".part")
    req = urllib.request.Request(url, headers={"User-Agent": "WhiteSee-Updater"})
    with urllib.request.urlopen(req, timeout=timeout) as resp, open(tmp_path, "wb") as fp:
        total = int(resp.headers.get("Content-Length") or 0)
        done = 0
        while True:
            if cancel_check and cancel_check():
                raise RuntimeError("已取消下载")
            chunk = resp.read(65536)
            if not chunk:
                break
            fp.write(chunk)
            done += len(chunk)
            if progress_cb:
                progress_cb(done, total)
    os.replace(tmp_path, dest)
    return dest


def get_update_temp_dir() -> Path:
    """Return a clean temporary staging folder inside system %TEMP%."""
    d = Path(tempfile.gettempdir()) / "WhiteSeeUpdate"
    d.mkdir(parents=True, exist_ok=True)
    return d


def _ps_single_quote(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def prepare_portable_extract(zip_path: Path) -> Path:
    """Extract portable zip archive into staging dir and return root directory containing WhiteSee.exe."""
    import shutil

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


def launch_update_install(
    downloaded_path: Path,
    is_setup: bool,
    prepared_dir: Path | None = None,
) -> tuple[bool, str]:
    """Apply downloaded update cleanly in background (Setup silent install OR Portable robocopy swap + relaunch)."""
    if sys.platform != "win32":
        return False, "仅支持 Windows 自动安装"

    stage_base = get_update_temp_dir()
    pid = os.getpid()

    if is_setup:
        if not getattr(sys, "frozen", False):
            flags = 0x00000008 | 0x00000200
            subprocess.Popen([str(downloaded_path)], creationflags=flags, close_fds=True)
            return False, "开发模式已为您启动安装向导"

        exe_path = Path(sys.executable).resolve()
        ps1_path = stage_base / "apply_setup_update.ps1"
        setup_q = _ps_single_quote(str(downloaded_path))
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
            f"    if (Test-Path {exe_q}) {{ Start-Process -FilePath {exe_q} }}\r\n"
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
    stage_q = _ps_single_quote(str(stage_base))
    ps_script = (
        f"Wait-Process -Id {pid} -Timeout 25 -ErrorAction SilentlyContinue\r\n"
        "Start-Sleep -Milliseconds 400\r\n"
        f"& robocopy {src_q} {dst_q} /E /R:6 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null\r\n"
        "$rc = $LASTEXITCODE\r\n"
        "if ($rc -lt 8) {\r\n"
        f"    if (Test-Path {exe_q}) {{ Start-Process -FilePath {exe_q} }}\r\n"
        f"    Remove-Item -Path {stage_q} -Recurse -Force -ErrorAction SilentlyContinue\r\n"
        "} else {\r\n"
        f"    Start-Process explorer.exe -ArgumentList ('/select,' + {_ps_single_quote(str(downloaded_path))})\r\n"
        "}\r\n"
    )
    ps1_path.write_text(ps_script, encoding="utf-8-sig")
    _spawn_detached_ps1(ps1_path)
    return True, "正在自动替换更新文件并重启 WhiteSee…"
