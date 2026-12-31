"""Cross-platform stdlib unit tests for WhiteSee Windows core modules."""

from __future__ import annotations

import hashlib
import http.server
import importlib.util
import os
import re
import sys
import tempfile
import threading
import time
import types
import unittest
from pathlib import Path

WINDOWS_ROOT = Path(__file__).resolve().parents[1]
if str(WINDOWS_ROOT) not in sys.path:
    sys.path.insert(0, str(WINDOWS_ROOT))


def _install_pyside6_stubs() -> None:
    if importlib.util.find_spec("PySide6") is not None:
        return

    pyside6 = types.ModuleType("PySide6")
    qtcore = types.ModuleType("PySide6.QtCore")
    qtgui = types.ModuleType("PySide6.QtGui")

    class _DummySignalInstance:
        def __init__(self) -> None:
            self._slots = []

        def connect(self, fn) -> None:
            self._slots.append(fn)

        def emit(self, *args) -> None:
            for fn in list(self._slots):
                fn(*args)

    class _DummySignal:
        def __init__(self, *args, **kwargs) -> None:
            self._name = None

        def __set_name__(self, owner, name) -> None:
            self._name = f"_sig_{name}"

        def __get__(self, instance, owner):
            if instance is None:
                return self
            sig = instance.__dict__.get(self._name)
            if sig is None:
                sig = _DummySignalInstance()
                instance.__dict__[self._name] = sig
            return sig

    class _QObject:
        def __init__(self, parent=None) -> None:
            pass

    class _QRunnable:
        def __init__(self) -> None:
            pass

        def setAutoDelete(self, _v: bool) -> None:
            pass

    class _QThreadPool:
        _inst = None

        @classmethod
        def globalInstance(cls):
            if cls._inst is None:
                cls._inst = cls()
            return cls._inst

        def start(self, _task, priority: int = 0) -> None:
            pass

    class _QImage:
        def __init__(self, byte_size: int = 0, null: bool = False) -> None:
            self._bytes = byte_size
            self._null = null

        def isNull(self) -> bool:
            return self._null

        def sizeInBytes(self) -> int:
            return self._bytes

    class _QPixmap:
        @classmethod
        def fromImage(cls, img):
            return cls()

        def isNull(self) -> bool:
            return False

    class _FakeQRectF:
        def __init__(self, x: float = 0.0, y: float = 0.0, w: float = 0.0, h: float = 0.0) -> None:
            self._x = float(x)
            self._y = float(y)
            self._w = float(w)
            self._h = float(h)

        def x(self) -> float:
            return self._x

        def y(self) -> float:
            return self._y

        def width(self) -> float:
            return self._w

        def height(self) -> float:
            return self._h

    qtcore.QByteArray = bytes
    qtcore.QMarginsF = object
    qtcore.QObject = _QObject
    qtcore.QRect = object
    qtcore.QRectF = _FakeQRectF
    qtcore.QRunnable = _QRunnable
    qtcore.QSize = tuple
    qtcore.QSizeF = tuple
    qtcore.Qt = types.SimpleNamespace(
        AspectRatioMode=types.SimpleNamespace(KeepAspectRatio=0),
        TransformationMode=types.SimpleNamespace(SmoothTransformation=1),
        GlobalColor=types.SimpleNamespace(transparent=0),
    )
    qtcore.QThreadPool = _QThreadPool
    qtcore.Signal = _DummySignal

    qtgui.QColor = object
    qtgui.QFont = object
    qtgui.QImage = _QImage
    qtgui.QImageReader = object
    qtgui.QPageLayout = object
    qtgui.QPageSize = object
    qtgui.QPainter = object
    qtgui.QPainterPath = object
    qtgui.QPdfWriter = object
    qtgui.QPen = object
    qtgui.QPixmap = _QPixmap
    qtgui.QTransform = object

    sys.modules["PySide6"] = pyside6
    sys.modules["PySide6.QtCore"] = qtcore
    sys.modules["PySide6.QtGui"] = qtgui


_install_pyside6_stubs()

from picview.core import config, folder_scanner, image_loader, media_engine, ocr_engine, updater  # noqa: E402


class TestFolderScanner(unittest.TestCase):
    def test_live_mov_suppression_restricted_to_live_stills(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # IMG.heic + IMG.mov -> IMG.heic preferred over companion .mov
            (root / "IMG.heic").write_bytes(b"h")
            (root / "IMG.mov").write_bytes(b"m")
            picked = folder_scanner.find_first_media_in_folder(root)
            self.assertTrue(picked and picked.endswith("IMG.heic"))

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # a_clip.mov + a_clip.png -> png is not a Live Photo still, so mov is NOT suppressed
            (root / "a_clip.mov").write_bytes(b"m")
            (root / "a_clip.png").write_bytes(b"p")
            # Natural order puts .mov before .png when not suppressed
            picked = folder_scanner.find_first_media_in_folder(root)
            self.assertTrue(picked and picked.endswith("a_clip.mov"))

    def test_skips_noise_dirs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            nm = root / "node_modules"
            nm.mkdir()
            (nm / "hidden.png").write_bytes(b"x")
            pc = root / "__pycache__"
            pc.mkdir()
            (pc / "cached.png").write_bytes(b"x")
            real = root / "real.png"
            real.write_bytes(b"r")
            found = folder_scanner.scan_folder(root, recursive=True)
            self.assertEqual([Path(p).name for p in found], ["real.png"])


class TestUpdater(unittest.TestCase):
    def test_prerelease_semver(self) -> None:
        self.assertFalse(updater.is_newer_version("1.12.0-beta.1", "1.12.0"))
        self.assertTrue(updater.is_newer_version("1.12.0", "1.12.0-beta.1"))
        self.assertTrue(updater.is_newer_version("1.12.0-beta.2", "1.12.0-beta.1"))
        self.assertTrue(updater.is_newer_version("1.12.0-beta.10", "1.12.0-beta.2"))
        self.assertFalse(updater.is_newer_version("1.12.0+build.1", "1.12.0"))
        self.assertEqual(updater.compare_versions("1.12.0+b1", "1.12.0+b2"), 0)

    def test_manifest_parser_and_fail_closed_cache(self) -> None:
        payload = b"MZ" + b"A" * 2048
        digest = hashlib.sha256(payload).hexdigest()
        self.assertEqual(updater.parse_sha256_manifest(f"deadbeef  a.exe\n", "a.exe"), "")
        self.assertEqual(updater.parse_sha256_manifest(f"{digest} *WhiteSee-Setup.exe\n", "WhiteSee-Setup.exe"), digest)

        with tempfile.TemporaryDirectory() as tmp:
            cdir = Path(tmp)
            pkg = cdir / "WhiteSee-9.9.1-Windows-x64-Setup.exe"
            pkg.write_bytes(payload)
            updater._write_cache_meta(cdir, "9.9.1", pkg.name, len(payload), digest)
            # Fail closed when expected_sha256 is empty
            self.assertIsNone(updater.find_cached_package("9.9.1", pkg.name, True, len(payload), "", cache_dir=cdir))
            # Reject mismatch
            self.assertIsNone(updater.find_cached_package("9.9.1", pkg.name, True, len(payload), "0" * 64, cache_dir=cdir))
            # Accept exact match
            self.assertEqual(updater.find_cached_package("9.9.1", pkg.name, True, len(payload), digest, cache_dir=cdir), pkg)

    def test_parallel_range_download_and_bad_content_range(self) -> None:
        payload = b"MZ" + os.urandom(2 * 1024 * 1024 + 12345)
        digest = hashlib.sha256(payload).hexdigest()
        bad_range = {"enabled": False}

        class _Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, format, *args) -> None:  # noqa: A002
                pass

            def do_GET(self) -> None:
                rng = self.headers.get("Range")
                if rng:
                    m = re.match(r"bytes=(\d+)-(\d+)", rng)
                    start, end = int(m.group(1)), min(int(m.group(2)), len(payload) - 1)
                    body = payload[start : end + 1]
                    reported_start = start + 1 if bad_range["enabled"] and start > 0 else start
                    self.send_response(206)
                    self.send_header("Content-Range", f"bytes {reported_start}-{end}/{len(payload)}")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                else:
                    self.send_response(200)
                    self.send_header("Content-Length", str(len(payload)))
                    self.end_headers()
                    self.wfile.write(payload)

        srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        th = threading.Thread(target=srv.serve_forever, daemon=True)
        th.start()
        try:
            url = f"http://127.0.0.1:{srv.server_port}/WhiteSee-Setup.exe"
            with tempfile.TemporaryDirectory() as tmp:
                dest = Path(tmp) / "setup.exe"
                # Fail closed without SHA-256
                with self.assertRaises(ValueError):
                    updater.download_file(url, dest, expected_size=len(payload), expected_sha256="", is_setup=True, route_candidates=[("local", url)])
                # Valid parallel range download
                out = updater.download_file(url, dest, expected_size=len(payload), expected_sha256=digest, is_setup=True, route_candidates=[("local", url)])
                self.assertEqual(hashlib.sha256(out.read_bytes()).hexdigest(), digest)
                # Direct _download_parallel_ranges rejects shifted Content-Range
                bad_range["enabled"] = True
                tmp_part = Path(tmp) / "bad.part"
                with self.assertRaises(ValueError):
                    updater._download_parallel_ranges(url, tmp_part, len(payload), "local", lambda *_: None, None, 5.0)
        finally:
            srv.shutdown()
            srv.server_close()


class TestMediaEngine(unittest.TestCase):
    def test_motion_photo_streaming_and_cache_prune(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            fake_mp4 = b"\x00\x00\x00\x18ftypmp42" + b"V" * 6000
            jpg_head = b"\xff\xd8\xff\xe1" + f'MicroVideoOffset="{len(fake_mp4)}" '.encode() + b"J" * 5000 + b"\xff\xd9"
            motion = root / "pixel.jpg"
            motion.write_bytes(jpg_head + fake_mp4)
            extracted = media_engine.find_live_photo_video(str(motion))
            self.assertIsNotNone(extracted)
            self.assertEqual(Path(extracted).read_bytes(), fake_mp4)
            Path(extracted).unlink(missing_ok=True)

            # Prune evicts oldest files while sparing .tmp
            cdir = root / "cache"
            cdir.mkdir()
            old_f = cdir / "old.mp4"
            new_f = cdir / "new.mp4"
            tmp_f = cdir / "active.tmp"
            old_f.write_bytes(b"1" * 1000)
            new_f.write_bytes(b"2" * 1000)
            tmp_f.write_bytes(b"3" * 500)
            os.utime(old_f, (time.time() - 100, time.time() - 100))
            media_engine._prune_temp_cache(cdir, max_bytes=1200)
            self.assertFalse(old_f.exists())
            self.assertTrue(new_f.exists())
            self.assertTrue(tmp_f.exists())

    def test_scrub_engine_joins_all_filmstrip_threads(self) -> None:
        eng = media_engine.VideoScrubEngine()
        started = []

        def _fake_run(gen, _path, _dur):
            started.append(gen)
            time.sleep(0.05)

        eng._run_filmstrip = _fake_run  # type: ignore[method-assign]
        eng.start_video("/nonexistent/a.mp4", 1000)
        eng.start_video("/nonexistent/b.mp4", 1000)
        time.sleep(0.01)
        eng.shutdown()
        self.assertEqual(len(started), 2)
        self.assertEqual(eng._filmstrip_threads, [])

    def test_transcode_options_normalization_and_validation(self) -> None:
        raw = media_engine.TranscodeOptions(
            video_codec="INVALID",
            quality_preset="unknown",
            crf=99,
            video_bitrate_kbps=-500,
            encode_speed="turbo",
            max_edge=-10,
            target_fps=999.0,
            audio_mode="weird",
            audio_bitrate_kbps=16,
            trim_start_sec=5.0,
            trim_end_sec=4.0,
        )
        norm = raw.normalized()
        self.assertEqual(norm.video_codec, "auto")
        self.assertEqual(norm.quality_preset, "high")
        self.assertEqual(norm.crf, 51)
        self.assertEqual(norm.video_bitrate_kbps, 0)
        self.assertEqual(norm.encode_speed, "medium")
        self.assertEqual(norm.max_edge, 0)
        self.assertEqual(norm.target_fps, 120.0)
        self.assertEqual(norm.audio_mode, "aac")
        self.assertEqual(norm.audio_bitrate_kbps, 64)
        self.assertEqual(norm.trim_end_sec, 0.0)
        self.assertEqual(norm.effective_crf(), 19)
        self.assertEqual(norm.effective_preset(), "medium")
        self.assertTrue(norm.requires_reencode())

        copy_clean = media_engine.TranscodeOptions(video_codec="copy")
        self.assertFalse(copy_clean.requires_reencode())
        self.assertEqual(
            media_engine.TranscodeOptions(quality_preset="compact").effective_crf(),
            28,
        )
        self.assertEqual(
            media_engine.TranscodeOptions(encode_speed="fast").effective_preset(),
            "veryfast",
        )

    def test_verify_transcoded_video_fail_closed(self) -> None:
        orig_probe = media_engine.probe_video
        try:
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                missing = root / "missing.mp4"
                ok, _ = media_engine.verify_transcoded_video(missing, 2000)
                self.assertFalse(ok)

                tiny = root / "tiny.mp4"
                tiny.write_bytes(b"0" * 128)
                ok, _ = media_engine.verify_transcoded_video(tiny, 2000)
                self.assertFalse(ok)

                clip = root / "clip.mp4"
                clip.write_bytes(b"V" * 4096)

                media_engine.probe_video = lambda _p: media_engine.VideoMeta(0, 0, 2000, 30.0, 60, "H264", True)
                ok, _ = media_engine.verify_transcoded_video(clip, 2000)
                self.assertFalse(ok)

                media_engine.probe_video = lambda _p: media_engine.VideoMeta(1280, 720, 1200, 30.0, 36, "H264", True)
                ok, msg = media_engine.verify_transcoded_video(clip, 5000)
                self.assertFalse(ok)
                self.assertIn("不完整", msg)

                media_engine.probe_video = lambda _p: media_engine.VideoMeta(1280, 720, 4800, 30.0, 144, "H264", True)
                ok, _ = media_engine.verify_transcoded_video(clip, 5000)
                self.assertTrue(ok)
        finally:
            media_engine.probe_video = orig_probe

    def test_convert_media_cancellation_and_no_blind_copy(self) -> None:
        called_transcode = []
        orig_tc = media_engine._transcode_video
        try:
            with tempfile.TemporaryDirectory() as tmp:
                src = Path(tmp) / "in.mp4"
                dst = Path(tmp) / "out.mp4"
                src.write_bytes(b"\x00\x00\x00\x18ftypmp42" + b"X" * 4096)

                # Cancelled before starting -> never creates destination
                ok, msg = media_engine.convert_media(str(src), dst, "mp4", cancel_check=lambda: True)
                self.assertFalse(ok)
                self.assertIn("取消", msg)
                self.assertFalse(dst.exists())

                # Non-copy codec on .mp4 -> .mp4 must invoke _transcode_video (no blind shutil.copy2)
                def _fake_tc(vp, dp, fmt, max_edge=0, options=None, progress_cb=None, stage_cb=None, cancel_check=None):
                    called_transcode.append((fmt, options.video_codec if options else None))
                    return True, str(dp)

                media_engine._transcode_video = _fake_tc
                ok, _ = media_engine.convert_media(
                    str(src),
                    dst,
                    "mp4",
                    transcode_options=media_engine.TranscodeOptions(video_codec="h264"),
                )
                self.assertTrue(ok)
                self.assertEqual(called_transcode, [("mp4", "h264")])
                self.assertFalse(any(p.name.startswith(".whitesee-tc-") for p in Path(tmp).iterdir()))
        finally:
            media_engine._transcode_video = orig_tc


class TestImageLoaderCache(unittest.TestCase):
    def test_byte_budget_and_stat_invalidation(self) -> None:
        class _FakeImage:
            def __init__(self, byte_size: int) -> None:
                self._bytes = byte_size

            def isNull(self) -> bool:
                return False

            def sizeInBytes(self) -> int:
                return self._bytes

        mgr = image_loader.ImageCacheManager(max_full_items=10, max_full_bytes=16 * 1024 * 1024)
        with tempfile.TemporaryDirectory() as tmp:
            p1 = Path(tmp) / "a.png"
            p2 = Path(tmp) / "b.png"
            p1.write_bytes(b"1" * 10)
            p2.write_bytes(b"2" * 10)
            img1 = image_loader.LoadedImage(str(p1), _FakeImage(10 * 1024 * 1024), 100, 100, "PNG")
            img2 = image_loader.LoadedImage(str(p2), _FakeImage(10 * 1024 * 1024), 100, 100, "PNG")
            mgr.put_cached(str(p1), img1)
            self.assertIsNotNone(mgr.get_cached(str(p1)))
            mgr.put_cached(str(p2), img2)
            # 10 MB + 10 MB > 16 MB -> p1 must be evicted
            self.assertIsNone(mgr.get_cached(str(p1)))
            self.assertIsNotNone(mgr.get_cached(str(p2)))
            # Overwrite p2 with new size -> old cache key misses
            p2.write_bytes(b"2" * 50)
            self.assertIsNone(mgr.get_cached(str(p2)))
            g0 = mgr._current_gen()
            mgr.cancel_pending()
            self.assertEqual(mgr._current_gen(), g0 + 1)


class TestDragAndAutoOcr(unittest.TestCase):
    def test_auto_ocr_default_enabled_and_char_boxes(self) -> None:
        self.assertTrue(config.AppConfig().auto_ocr_enabled)
        rect_cls = ocr_engine.QRectF
        line0 = ocr_engine.OcrLineBox(
            text="Hello World",
            rect=rect_cls(10, 20, 120, 24),
            words=[("Hello", rect_cls(10, 20, 50, 24)), ("World", rect_cls(70, 20, 60, 24))],
        )
        line1 = ocr_engine.OcrLineBox(
            text="中文",
            rect=rect_cls(10, 60, 40, 24),
        )
        chars = ocr_engine.build_ocr_char_boxes([line0, line1])
        self.assertEqual("".join(c[2] for c in chars if c[1] == 0), "Hello World")
        self.assertEqual("".join(c[2] for c in chars if c[1] == 1), "中文")
        self.assertEqual([c[0] for c in chars], list(range(len(chars))))

    def test_canvas_disables_photo_window_drag(self) -> None:
        canvas_src = (WINDOWS_ROOT / "picview" / "ui" / "canvas.py").read_text(encoding="utf-8")
        self.assertNotIn("_win_drag_press_global", canvas_src)
        self.assertNotIn("win.move(", canvas_src)
        main_src = (WINDOWS_ROOT / "picview" / "ui" / "main_window.py").read_text(encoding="utf-8")
        self.assertNotIn("canvas_drag_window.connect", main_src)
        self.assertIn("titlebar.drag_requested.connect(self._start_system_move)", main_src)


class TestPortraitVideoChrome(unittest.TestCase):
    def test_auto_hide_video_controls_default_and_compact_layout(self) -> None:
        self.assertTrue(config.AppConfig().auto_hide_video_controls)
        try:
            from PySide6.QtWidgets import QApplication
            from picview.ui.overlays import FloatingTitleBar
            from picview.ui.video_bar import VideoControlBar
        except Exception as exc:
            self.skipTest(f"Qt widgets unavailable: {exc}")

        app = QApplication.instance() or QApplication([])
        self.assertIsNotNone(app)
        self.assertTrue(VideoControlBar.should_use_compact(1080, True))
        self.assertTrue(VideoControlBar.should_use_compact(640, False))
        self.assertFalse(VideoControlBar.should_use_compact(1080, False))

        bar = VideoControlBar()
        bar.set_compact_mode(True)
        self.assertEqual(bar.height(), 38)
        self.assertFalse(bar.btn_more.isHidden())
        self.assertTrue(bar.btn_b5.isHidden())
        self.assertTrue(bar.volume_slider.isHidden())
        self.assertLessEqual(bar.target_width(460), 436)

        bar.set_compact_mode(False)
        self.assertEqual(bar.height(), 46)
        self.assertTrue(bar.btn_more.isHidden())
        self.assertFalse(bar.btn_b5.isHidden())
        bar.deleteLater()

        title = FloatingTitleBar()
        title.set_compact_mode(True, width=460)
        self.assertEqual(title.height(), 36)
        self.assertTrue(title.lbl_meta.isHidden())
        title.set_compact_mode(False, width=1080)
        self.assertEqual(title.height(), 44)
        self.assertFalse(title.lbl_meta.isHidden())
        title.deleteLater()

        main_src = (WINDOWS_ROOT / "picview" / "ui" / "main_window.py").read_text(encoding="utf-8")
        self.assertIn("not self._is_pure_video_mode()", main_src)


if __name__ == "__main__":
    unittest.main()
