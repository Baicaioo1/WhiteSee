"""GitHub Releases update checker, downloader with progress, and safe in-place relauncher."""

from __future__ import annotations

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


@dataclass
class UpdateInfo:
    version: str
    tag: str
    notes: str
    html_url: str
    setup_url: str
    portable_url: str


def parse_version(tag: str) -> tuple[int, ...]:
    """Parse 'v1.11.0' or '1.11.0' into a comparable tuple of ints."""
    nums = [int(x) for x in re.findall(r"\d+", tag or "")]
    return tuple(nums) if nums else (0,)


def _fallback_asset_urls(tag: str) -> tuple[str, str]:
    ver = tag.lstrip("vV")
    base = f"https://github.com/{GITHUB_REPO}/releases/download/{tag}"
    return (
        f"{base}/WhiteSee-{ver}-Windows-x64-Setup.exe",
        f"{base}/WhiteSee-{ver}-Windows-x64-Portable.zip",
    )


def _check_via_web_redirect(timeout: float) -> UpdateInfo | None:
    req = urllib.request.Request(WEB_LATEST_URL, headers={"User-Agent": "WhiteSee-Updater"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        final_url = resp.geturl()
    m = re.search(r"/releases/tag/([^/?#]+)", final_url)
    if not m:
        return None
    tag = m.group(1)
    ver = tag.lstrip("vV")
    setup_url, portable_url = _fallback_asset_urls(tag)
    return UpdateInfo(
        version=ver,
        tag=tag,
        notes=f"发现新版本 {tag}（点击「浏览器打开发布页」或直接下载更新包查看完整说明）。",
        html_url=final_url,
        setup_url=setup_url,
        portable_url=portable_url,
    )


def check_for_updates(current_version: str, timeout: float = 10.0) -> UpdateInfo | None:
    """Query latest GitHub Release and return UpdateInfo if remote version > current_version."""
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
            info = UpdateInfo(
                version=ver,
                tag=tag,
                notes=str(payload.get("body") or "").strip(),
                html_url=str(payload.get("html_url") or f"https://github.com/{GITHUB_REPO}/releases/tag/{tag}"),
                setup_url=setup_url,
                portable_url=portable_url,
            )
    except Exception:
        info = _check_via_web_redirect(timeout)

    if info is None:
        return None
    if parse_version(info.version) > parse_version(current_version):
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


def launch_update_install(downloaded_path: Path, is_setup: bool) -> tuple[bool, str]:
    """Apply downloaded update (Setup silent installer OR Portable atomic swap + relaunch)."""
    if sys.platform != "win32":
        return False, "仅支持 Windows 自动安装"

    flags = 0x00000008 | 0x00000200  # DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP
    if is_setup:
        subprocess.Popen(
            [str(downloaded_path), "/SILENT", "/CLOSEAPPLICATIONS", "/RESTARTAPPLICATIONS"],
            creationflags=flags,
            close_fds=True,
        )
        return True, "正在启动安装程序完成更新…"

    if not getattr(sys, "frozen", False):
        subprocess.Popen(["explorer", "/select,", str(downloaded_path)])
        return False, f"开发模式请手动运行更新包：{downloaded_path}"

    # Portable build: extract zip and run tiny swapper cmd after current PID exits
    app_dir = Path(sys.executable).resolve().parent
    exe_path = Path(sys.executable).resolve()
    stage = Path(tempfile.gettempdir()) / "WhiteSeeUpdate" / "extracted"
    if stage.exists():
        import shutil

        shutil.rmtree(stage, ignore_errors=True)
    stage.mkdir(parents=True, exist_ok=True)

    with zipfile.ZipFile(downloaded_path, "r") as zf:
        zf.extractall(stage)

    src_root = stage
    entries = list(stage.iterdir())
    if len(entries) == 1 and entries[0].is_dir():
        src_root = entries[0]

    pid = os.getpid()
    cmd_path = stage.parent / "apply_update.cmd"
    cmd_script = (
        "@echo off\r\n"
        "setlocal\r\n"
        "set /a count=0\r\n"
        ":waitloop\r\n"
        f'tasklist /FI "PID eq {pid}" 2>nul | find "{pid}" >nul\r\n'
        "if not errorlevel 1 (\r\n"
        "  set /a count+=1\r\n"
        "  if %count% GEQ 25 goto apply\r\n"
        "  timeout /t 1 /nobreak >nul\r\n"
        "  goto waitloop\r\n"
        ")\r\n"
        ":apply\r\n"
        f'xcopy /E /Y /I /Q "{src_root}\\*" "{app_dir}\\" >nul\r\n'
        f'start "" "{exe_path}"\r\n'
    )
    cmd_path.write_text(cmd_script, encoding="mbcs", errors="ignore")
    create_no_window = 0x08000000
    subprocess.Popen(
        ["cmd.exe", "/c", str(cmd_path)],
        creationflags=create_no_window | 0x00000200,
        close_fds=True,
    )
    return True, "正在替换绿色版文件并自动重启…"
