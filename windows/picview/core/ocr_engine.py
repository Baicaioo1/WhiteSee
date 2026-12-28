"""Offline Windows Native OCR powered by WinRT Windows.Media.Ocr (lazy-loaded on demand)."""

from __future__ import annotations

import re
import threading
from dataclasses import dataclass, field

from PySide6.QtCore import QObject, QRectF, QRunnable, Qt, QThreadPool, Signal
from PySide6.QtGui import QImage

_CJK_SPACE_RE = re.compile(
    r"(?<=[\u4e00-\u9fff\u3400-\u4dbf\u3000-\u303f\uff00-\uffef])\s+"
    r"(?=[\u4e00-\u9fff\u3400-\u4dbf\u3000-\u303f\uff00-\uffef])"
)


@dataclass
class OcrLineBox:
    text: str
    rect: QRectF  # In original image pixel coordinates
    words: list[tuple[str, QRectF]] = field(default_factory=list)


def build_ocr_char_boxes(lines: list[OcrLineBox]) -> list[tuple[int, int, str, QRectF]]:
    """Build flat (char_id, line_idx, char_text, char_rect) boxes for inline drag-selection."""
    chars: list[tuple[int, int, str, QRectF]] = []
    next_id = 0
    for line_idx, line in enumerate(lines):
        if line.words:
            for w_idx, (w_text, w_rect) in enumerate(line.words):
                text = str(w_text or "")
                n = len(text)
                if n > 0:
                    cw = max(1.0, float(w_rect.width())) / float(n)
                    wx = float(w_rect.x())
                    wy = float(w_rect.y())
                    wh = max(1.0, float(w_rect.height()))
                    for i, ch in enumerate(text):
                        chars.append((next_id, line_idx, ch, QRectF(wx + i * cw, wy, cw, wh)))
                        next_id += 1
                if w_idx + 1 < len(line.words):
                    next_w_rect = line.words[w_idx + 1][1]
                    gap_x = float(w_rect.x() + w_rect.width())
                    gap_w = max(0.0, float(next_w_rect.x()) - gap_x)
                    if gap_w >= 1.5:
                        chars.append((next_id, line_idx, " ", QRectF(gap_x, float(w_rect.y()), gap_w, max(1.0, float(w_rect.height())))))
                        next_id += 1
        elif line.text:
            text = str(line.text)
            n = len(text)
            cw = max(1.0, float(line.rect.width())) / float(max(1, n))
            lx = float(line.rect.x())
            ly = float(line.rect.y())
            lh = max(1.0, float(line.rect.height()))
            for i, ch in enumerate(text):
                chars.append((next_id, line_idx, ch, QRectF(lx + i * cw, ly, cw, lh)))
                next_id += 1
    return chars


@dataclass
class OcrResult:
    full_text: str = ""
    lines: list[OcrLineBox] = field(default_factory=list)
    language: str = ""
    error: str = ""


def _clean_ocr_text(text: str) -> str:
    return _CJK_SPACE_RE.sub("", text.strip())


def get_available_ocr_languages() -> list[tuple[str, str]]:
    """Return list of (language_tag, display_name) installed on Windows (lazy WinRT load)."""
    try:
        from winrt.windows.media.ocr import OcrEngine

        langs = OcrEngine.available_recognizer_languages
        result: list[tuple[str, str]] = [("auto", "自动选择（跟随系统）")]
        for lang in langs:
            result.append((lang.language_tag, f"{lang.display_name} ({lang.language_tag})"))
        return result
    except Exception:
        return [("auto", "自动选择（跟随系统）")]


def run_ocr_on_qimage(qimg: QImage, lang_tag: str = "auto") -> OcrResult:
    """Run fast offline Windows WinRT OCR directly on a QImage using native callbacks."""
    try:
        from winrt.windows.foundation import AsyncStatus
        from winrt.windows.globalization import Language
        from winrt.windows.graphics.imaging import BitmapPixelFormat, SoftwareBitmap
        from winrt.windows.media.ocr import OcrEngine
        from winrt.windows.storage.streams import Buffer
    except Exception:
        return OcrResult(error="未检测到 Windows WinRT OCR 组件。")

    if qimg.isNull():
        return OcrResult(error="当前没有可识别的图片。")

    scale_back = 1.0
    work_img = qimg
    max_dim = 4096
    if qimg.width() > max_dim or qimg.height() > max_dim:
        work_img = qimg.scaled(
            max_dim,
            max_dim,
            Qt.AspectRatioMode.KeepAspectRatio,
            Qt.TransformationMode.SmoothTransformation,
        )
        scale_back = qimg.width() / max(1, work_img.width())

    rgba = work_img.convertToFormat(QImage.Format.Format_RGBA8888)
    w, h = rgba.width(), rgba.height()
    bpl = rgba.bytesPerLine()
    ptr = rgba.constBits()
    if bpl == w * 4:
        raw_bytes = bytes(ptr[: h * bpl])
    else:
        src = memoryview(ptr)
        raw_bytes = b"".join(bytes(src[y * bpl : y * bpl + w * 4]) for y in range(h))

    try:
        engine = None
        used_lang = ""
        if lang_tag and lang_tag != "auto":
            try:
                lang = Language(lang_tag)
                if OcrEngine.is_language_supported(lang):
                    engine = OcrEngine.try_create_from_language(lang)
                    used_lang = lang.display_name
            except Exception:
                engine = None

        if engine is None:
            engine = OcrEngine.try_create_from_user_profile_languages()
            if engine is not None and engine.recognizer_language:
                used_lang = engine.recognizer_language.display_name

        if engine is None:
            avail = list(OcrEngine.available_recognizer_languages)
            if avail:
                engine = OcrEngine.try_create_from_language(avail[0])
                used_lang = avail[0].display_name

        if engine is None:
            return OcrResult(
                error="当前 Windows 未安装可用的 OCR 语言包。请在 Windows「设置 → 时间和语言 → 语言」中添加中文或英语语言包。"
            )

        buf = Buffer(len(raw_bytes))
        buf.length = len(raw_bytes)
        memoryview(buf)[:] = raw_bytes
        sbmp = SoftwareBitmap.create_copy_from_buffer(buf, BitmapPixelFormat.RGBA8, w, h)

        done_evt = threading.Event()
        holder: list[object] = []
        err_holder: list[str] = []

        op = engine.recognize_async(sbmp)

        def _on_completed(async_op, status) -> None:
            try:
                if status == AsyncStatus.COMPLETED:
                    holder.append(async_op.get_results())
                else:
                    err_holder.append(f"OCR 任务未完成 (状态: {status})")
            except Exception as exc:
                err_holder.append(str(exc))
            finally:
                done_evt.set()

        op.completed = _on_completed
        if not done_evt.wait(timeout=15.0):
            return OcrResult(error="OCR 识别超时，请重试。")
        if err_holder:
            return OcrResult(error=err_holder[0])
        if not holder:
            return OcrResult(error="未获取到 OCR 结果。")

        win_res = holder[0]
        lines: list[OcrLineBox] = []
        text_lines: list[str] = []
        for line in win_res.lines:
            words = list(line.words)
            if not words:
                continue
            word_boxes: list[tuple[str, QRectF]] = []
            for wd in words:
                wx = float(wd.bounding_rect.x) * scale_back
                wy = float(wd.bounding_rect.y) * scale_back
                ww = float(wd.bounding_rect.width) * scale_back
                wh = float(wd.bounding_rect.height) * scale_back
                word_boxes.append((str(wd.text or ""), QRectF(wx, wy, ww, wh)))
            min_x = min(wd.bounding_rect.x for wd in words) * scale_back
            min_y = min(wd.bounding_rect.y for wd in words) * scale_back
            max_x = max(wd.bounding_rect.x + wd.bounding_rect.width for wd in words) * scale_back
            max_y = max(wd.bounding_rect.y + wd.bounding_rect.height for wd in words) * scale_back
            cleaned = _clean_ocr_text(line.text)
            if cleaned:
                text_lines.append(cleaned)
                lines.append(
                    OcrLineBox(
                        text=cleaned,
                        rect=QRectF(min_x, min_y, max_x - min_x, max_y - min_y),
                        words=word_boxes,
                    )
                )

        return OcrResult(
            full_text="\n".join(text_lines),
            lines=lines,
            language=used_lang,
        )
    except Exception as exc:
        return OcrResult(error=f"OCR 识别异常: {exc}")


class _OcrSignals(QObject):
    finished = Signal(int, object)  # generation, OcrResult


class _OcrTask(QRunnable):
    def __init__(self, qimg: QImage, lang_tag: str, generation: int, signals: _OcrSignals) -> None:
        super().__init__()
        self.qimg = qimg.copy()
        self.lang_tag = lang_tag
        self.generation = int(generation)
        self.signals = signals
        self.setAutoDelete(True)

    def run(self) -> None:
        res = run_ocr_on_qimage(self.qimg, self.lang_tag)
        try:
            self.signals.finished.emit(self.generation, res)
        except RuntimeError:
            pass


class AsyncOcrRunner(QObject):
    """Non-blocking OCR runner emitting (generation, OcrResult) on completion."""

    completed = Signal(int, object)

    def __init__(self, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._signals = _OcrSignals()
        self._signals.finished.connect(self.completed.emit)

    def start(self, qimg: QImage, lang_tag: str = "auto", generation: int = 0) -> None:
        task = _OcrTask(qimg, lang_tag, generation, self._signals)
        QThreadPool.globalInstance().start(task)
