"""Signature Picview '贴图/钉图' (Pin to Desktop) frameless always-on-top floating window."""

from __future__ import annotations

from PySide6.QtCore import QPoint, QRect, QRectF, QSize, Qt, QTimer, Signal
from PySide6.QtGui import (
    QColor,
    QGuiApplication,
    QImage,
    QKeyEvent,
    QMouseEvent,
    QPainter,
    QPainterPath,
    QPen,
    QPixmap,
    QTransform,
    QWheelEvent,
)
from PySide6.QtWidgets import (
    QHBoxLayout,
    QLabel,
    QMenu,
    QPlainTextEdit,
    QPushButton,
    QSizeGrip,
    QSlider,
    QVBoxLayout,
    QWidget,
)

from ..core.win_integration import apply_windows_dwm_style
from .theme import get_icon, make_glass_panel_style, make_icon_btn_style


class PinImageWindow(QWidget):
    """Borderless floating reference image pinned on the Windows desktop.

    Interactions:
    - Drag anywhere: move smoothly across desktop
    - Mouse wheel: scale window size proportionally around cursor
    - Ctrl + Wheel / Alt + Wheel: adjust opacity (15% - 100%)
    - Hover: reveals minimal top-right glass control pill
    - Double-click / Esc: close pinned window
    - Right-click: full context menu
    """

    closed = Signal(object)  # self
    open_in_viewer = Signal(QImage)

    def __init__(self, image: QImage, title: str = "贴图", parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._qimage = image.copy()
        self._pixmap = QPixmap.fromImage(self._qimage)
        self._title = title
        self._aspect = max(0.05, self._qimage.width() / max(1, self._qimage.height()))
        self._opacity_val = 1.0
        self._on_top = True
        self._show_border = True
        self._dragging = False
        self._drag_offset = QPoint()

        self.setWindowTitle(f"WhiteSee 贴图 - {title}")
        self.setWindowFlags(
            Qt.WindowType.FramelessWindowHint
            | Qt.WindowType.WindowStaysOnTopHint
            | Qt.WindowType.Tool
        )
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setMouseTracking(True)
        self.setCursor(Qt.CursorShape.SizeAllCursor)

        # Initial size capped to 60% of primary screen while preserving aspect ratio
        screen = QGuiApplication.primaryScreen()
        max_w, max_h = 720, 560
        if screen:
            avail = screen.availableGeometry()
            max_w = int(avail.width() * 0.55)
            max_h = int(avail.height() * 0.55)

        init_w = self._qimage.width()
        init_h = self._qimage.height()
        if init_w > max_w or init_h > max_h:
            scale = min(max_w / init_w, max_h / init_h)
            init_w = max(120, int(init_w * scale))
            init_h = max(80, int(init_h * scale))
        self.resize(init_w, init_h)

        # Floating hover mini control pill
        self._bar = QWidget(self)
        self._bar.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        self._bar.setObjectName("PinMiniBar")
        self._bar.setStyleSheet(f"QWidget#PinMiniBar {{ {make_glass_panel_style(radius=10, alpha=224)} }}")
        self._bar.setCursor(Qt.CursorShape.ArrowCursor)
        b_lay = QHBoxLayout(self._bar)
        b_lay.setContentsMargins(7, 4, 7, 4)
        b_lay.setSpacing(4)

        self._slider_op = QSlider(Qt.Orientation.Horizontal)
        self._slider_op.setRange(20, 100)
        self._slider_op.setValue(100)
        self._slider_op.setFixedWidth(64)
        self._slider_op.setToolTip("调节透明度 (Ctrl + 滚轮)")
        self._slider_op.valueChanged.connect(self._on_opacity_slider)
        b_lay.addWidget(self._slider_op)

        self._btn_rot = self._mini_btn("rotate_right", "向右旋转 90° (R)")
        self._btn_rot.clicked.connect(self.rotate_cw)
        b_lay.addWidget(self._btn_rot)

        self._btn_copy = self._mini_btn("copy", "复制贴图 (Ctrl+C)")
        self._btn_copy.clicked.connect(self.copy_to_clipboard)
        b_lay.addWidget(self._btn_copy)

        self._btn_close = self._mini_btn("close", "关闭贴图 (Esc / 双击)", danger=True)
        self._btn_close.clicked.connect(self.close)
        b_lay.addWidget(self._btn_close)

        self._bar.adjustSize()
        self._bar.hide()

        # Tiny HUD badge for zoom/opacity feedback
        self._hud = QLabel(self)
        self._hud.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self._hud.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents)
        self._hud.setStyleSheet(
            """
            QLabel {
                background: rgba(18, 20, 26, 220);
                color: #F8FAFC;
                border: 1px solid rgba(255, 255, 255, 32);
                border-radius: 8px;
                padding: 4px 10px;
                font-size: 12px;
                font-weight: 600;
            }
            """
        )
        self._hud.hide()
        self._hud_timer = QTimer(self)
        self._hud_timer.setSingleShot(True)
        self._hud_timer.timeout.connect(self._hud.hide)

    def _mini_btn(self, icon_name: str, tip: str, danger: bool = False) -> QPushButton:
        btn = QPushButton()
        btn.setIcon(get_icon(icon_name, "#F1F5F9", 13))
        btn.setIconSize(QSize(13, 13))
        btn.setFixedSize(22, 22)
        btn.setToolTip(tip)
        btn.setCursor(Qt.CursorShape.PointingHandCursor)
        btn.setStyleSheet(make_icon_btn_style(radius=6, danger=danger))
        return btn

    def showEvent(self, event) -> None:
        super().showEvent(event)
        apply_windows_dwm_style(int(self.winId()), rounded=False)
        self._reposition_controls()

    def _reposition_controls(self) -> None:
        self._bar.move(max(6, self.width() - self._bar.width() - 8), 8)
        if self._hud.isVisible():
            self._hud.move((self.width() - self._hud.width()) // 2, (self.height() - self._hud.height()) // 2)

    def _show_hud(self, text: str) -> None:
        self._hud.setText(text)
        self._hud.adjustSize()
        self._hud.move((self.width() - self._hud.width()) // 2, (self.height() - self._hud.height()) // 2)
        self._hud.show()
        self._hud.raise_()
        self._hud_timer.start(950)

    def _on_opacity_slider(self, val: int) -> None:
        self._opacity_val = max(0.15, min(1.0, val / 100.0))
        self.setWindowOpacity(self._opacity_val)
        self._show_hud(f"透明度 {val}%")

    def set_opacity_percent(self, pct: int) -> None:
        pct = max(15, min(100, pct))
        self._slider_op.blockSignals(True)
        self._slider_op.setValue(max(20, pct))
        self._slider_op.blockSignals(False)
        self._opacity_val = pct / 100.0
        self.setWindowOpacity(self._opacity_val)
        self._show_hud(f"透明度 {pct}%")

    def rotate_cw(self) -> None:
        tr = QTransform().rotate(90)
        self._qimage = self._qimage.transformed(tr, Qt.TransformationMode.SmoothTransformation)
        self._pixmap = QPixmap.fromImage(self._qimage)
        self._aspect = max(0.05, self._qimage.width() / max(1, self._qimage.height()))
        self.resize(self.height(), self.width())
        self.update()

    def flip_h(self) -> None:
        tr = QTransform().scale(-1.0, 1.0)
        self._qimage = self._qimage.transformed(tr, Qt.TransformationMode.SmoothTransformation)
        self._pixmap = QPixmap.fromImage(self._qimage)
        self.update()

    def set_scale_percent(self, pct: int) -> None:
        new_w = max(80, int(self._qimage.width() * pct / 100.0))
        new_h = max(60, int(self._qimage.height() * pct / 100.0))
        center = self.geometry().center()
        rect = QRect(0, 0, new_w, new_h)
        rect.moveCenter(center)
        self.setGeometry(rect)
        self._show_hud(f"{pct}%")

    def copy_to_clipboard(self) -> None:
        QGuiApplication.clipboard().setImage(self._qimage)
        self._show_hud("已复制贴图")

    def toggle_on_top(self) -> None:
        self._on_top = not self._on_top
        flags = self.windowFlags()
        if self._on_top:
            flags |= Qt.WindowType.WindowStaysOnTopHint
        else:
            flags &= ~Qt.WindowType.WindowStaysOnTopHint
        self.setWindowFlags(flags)
        self.show()
        self._show_hud("已置顶" if self._on_top else "取消置顶")

    def resizeEvent(self, event) -> None:
        super().resizeEvent(event)
        self._reposition_controls()

    def enterEvent(self, event) -> None:
        self._bar.show()
        self._bar.raise_()
        self._reposition_controls()
        super().enterEvent(event)

    def leaveEvent(self, event) -> None:
        self._bar.hide()
        super().leaveEvent(event)

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)

        rect = QRectF(self.rect()).adjusted(2, 2, -2, -2)
        clip = QPainterPath()
        clip.addRoundedRect(rect, 10, 10)
        p.setClipPath(clip)
        p.drawPixmap(rect, self._pixmap, QRectF(self._pixmap.rect()))

        p.setClipping(False)
        if self._show_border:
            p.setPen(QPen(QColor(255, 255, 255, 65), 1.5))
            p.drawPath(clip)

    def wheelEvent(self, event: QWheelEvent) -> None:
        delta = event.angleDelta().y()
        if delta == 0:
            return
        mods = event.modifiers()
        if mods & (Qt.KeyboardModifier.ControlModifier | Qt.KeyboardModifier.AltModifier):
            step = 5 if delta > 0 else -5
            self.set_opacity_percent(round(self._opacity_val * 100) + step)
            event.accept()
            return

        # Proportional resize around cursor
        factor = 1.10 if delta > 0 else (1.0 / 1.10)
        new_w = int(round(self.width() * factor))
        new_w = max(90, min(3200, new_w))
        new_h = max(60, int(round(new_w / self._aspect)))

        cursor_local = event.position()
        rx = cursor_local.x() / max(1, self.width())
        ry = cursor_local.y() / max(1, self.height())
        gpos = event.globalPosition()
        new_x = int(round(gpos.x() - rx * new_w))
        new_y = int(round(gpos.y() - ry * new_h))
        self.setGeometry(new_x, new_y, new_w, new_h)

        pct = round((new_w / max(1, self._qimage.width())) * 100)
        self._show_hud(f"{pct}%")
        event.accept()

    def mousePressEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self._dragging = True
            self._drag_offset = event.globalPosition().toPoint() - self.frameGeometry().topLeft()
            event.accept()
        elif event.button() == Qt.MouseButton.RightButton:
            self._show_context_menu(event.globalPosition().toPoint())
            event.accept()

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        if self._dragging:
            self.move(event.globalPosition().toPoint() - self._drag_offset)
            event.accept()

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self._dragging = False

    def mouseDoubleClickEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton:
            self.close()

    def keyPressEvent(self, event: QKeyEvent) -> None:
        key = event.key()
        if key == Qt.Key.Key_Escape:
            self.close()
        elif key == Qt.Key.Key_R:
            self.rotate_cw()
        elif key == Qt.Key.Key_H:
            self.flip_h()
        elif key == Qt.Key.Key_C and (event.modifiers() & Qt.KeyboardModifier.ControlModifier):
            self.copy_to_clipboard()
        elif key == Qt.Key.Key_1:
            self.set_scale_percent(100)

    def _show_context_menu(self, global_pos: QPoint) -> None:
        menu = QMenu(self)
        menu.addAction("实际大小 (100%)", lambda: self.set_scale_percent(100))
        menu.addAction("缩小至 50%", lambda: self.set_scale_percent(50))
        menu.addSeparator()

        op_menu = menu.addMenu("透明度")
        for pct in (100, 85, 70, 50, 30):
            op_menu.addAction(f"{pct}%", lambda p=pct: self.set_opacity_percent(p))

        menu.addAction("向右旋转 90° (R)", self.rotate_cw)
        menu.addAction("水平镜像 (H)", self.flip_h)
        menu.addAction(
            ("✓ " if self._on_top else "   ") + "始终置顶", self.toggle_on_top
        )
        menu.addAction(
            ("✓ " if self._show_border else "   ") + "显示微光边框", self._toggle_border
        )
        menu.addSeparator()
        menu.addAction("在看图窗口中打开", lambda: self.open_in_viewer.emit(self._qimage.copy()))
        menu.addAction("复制贴图 (Ctrl+C)", self.copy_to_clipboard)
        menu.addAction("关闭贴图 (Esc)", self.close)
        menu.exec(global_pos)

    def _toggle_border(self) -> None:
        self._show_border = not self._show_border
        self.update()

    def closeEvent(self, event) -> None:
        self.closed.emit(self)
        super().closeEvent(event)


class PinNoteWindow(QWidget):
    """Editable always-on-top desktop sticky note modeled after macOS WhiteSee TextPinView."""

    closed = Signal(object)

    def __init__(self, text: str = "", parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._drag_offset: QPoint | None = None
        self._warm_yellow = True
        self._font_pt = 12
        self._opacity_val = 1.0

        self.setWindowTitle("WhiteSee 桌面便签")
        self.setWindowFlags(
            Qt.WindowType.FramelessWindowHint
            | Qt.WindowType.WindowStaysOnTopHint
            | Qt.WindowType.Tool
        )
        self.resize(300, 220)
        self.setMinimumSize(180, 120)

        root = QVBoxLayout(self)
        root.setContentsMargins(0, 0, 0, 0)
        root.setSpacing(0)

        self.header = QWidget()
        self.header.setFixedHeight(28)
        self.header.setCursor(Qt.CursorShape.SizeAllCursor)
        h_lay = QHBoxLayout(self.header)
        h_lay.setContentsMargins(10, 2, 6, 2)
        h_lay.setSpacing(4)

        self.lbl_title = QLabel("便签 · 拖动此处")
        self.lbl_title.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        h_lay.addWidget(self.lbl_title)
        h_lay.addStretch(1)

        self.btn_theme = QPushButton("配色")
        self.btn_theme.setFixedSize(36, 20)
        self.btn_theme.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_theme.clicked.connect(self._toggle_theme)
        h_lay.addWidget(self.btn_theme)

        self.btn_copy = QPushButton("复制")
        self.btn_copy.setFixedSize(36, 20)
        self.btn_copy.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_copy.clicked.connect(self._copy_all)
        h_lay.addWidget(self.btn_copy)

        self.btn_close = QPushButton("×")
        self.btn_close.setFixedSize(22, 20)
        self.btn_close.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_close.clicked.connect(self.close)
        h_lay.addWidget(self.btn_close)
        root.addWidget(self.header)

        self.editor = QPlainTextEdit()
        self.editor.setPlainText(text)
        self.editor.setPlaceholderText("输入桌面便签文字…（Ctrl+滚轮调节透明度，Esc 关闭）")
        root.addWidget(self.editor, 1)

        foot = QHBoxLayout()
        foot.setContentsMargins(0, 0, 2, 2)
        foot.addStretch(1)
        grip = QSizeGrip(self)
        grip.setFixedSize(14, 14)
        foot.addWidget(grip)
        root.addLayout(foot)

        self._apply_note_theme()

    def showEvent(self, event) -> None:
        super().showEvent(event)
        apply_windows_dwm_style(int(self.winId()), rounded=True)

    def _apply_note_theme(self) -> None:
        if self._warm_yellow:
            # Exact macOS TextPinView warm sticky-note yellow: RGB(255, 240, 171) + ink RGB(56, 46, 23)
            self.setStyleSheet(
                f"""
                PinNoteWindow {{ background-color: #FFF0AB; border: 1px solid #E5CE72; }}
                QPlainTextEdit {{
                    background: transparent; border: none; padding: 8px 12px;
                    color: #382E17; font-size: {self._font_pt}pt;
                    selection-background-color: #0A84FF; selection-color: #FFFFFF;
                }}
                """
            )
            self.header.setStyleSheet("background: rgba(0, 0, 0, 14);")
            self.lbl_title.setStyleSheet("font-size: 11px; color: rgba(56, 46, 23, 155); background: transparent;")
            btn_qss = "QPushButton { background: rgba(0,0,0,16); border: none; border-radius: 4px; color: #382E17; font-size: 11px; } QPushButton:hover { background: rgba(0,0,0,34); }"
        else:
            self.setStyleSheet(
                f"""
                PinNoteWindow {{ background-color: #1B1D26; border: 1px solid rgba(255,255,255,34); }}
                QPlainTextEdit {{
                    background: transparent; border: none; padding: 8px 12px;
                    color: #F1F5F9; font-size: {self._font_pt}pt;
                }}
                """
            )
            self.header.setStyleSheet("background: rgba(255, 255, 255, 14);")
            self.lbl_title.setStyleSheet("font-size: 11px; color: rgba(226, 232, 240, 165); background: transparent;")
            btn_qss = "QPushButton { background: rgba(255,255,255,16); border: none; border-radius: 4px; color: #F1F5F9; font-size: 11px; } QPushButton:hover { background: rgba(255,255,255,34); }"

        self.btn_theme.setStyleSheet(btn_qss)
        self.btn_copy.setStyleSheet(btn_qss)
        self.btn_close.setStyleSheet(btn_qss + " QPushButton:hover { background: #EF4444; color: #FFFFFF; }")

    def _toggle_theme(self) -> None:
        self._warm_yellow = not self._warm_yellow
        self._apply_note_theme()

    def _copy_all(self) -> None:
        QGuiApplication.clipboard().setText(self.editor.toPlainText())

    def wheelEvent(self, event: QWheelEvent) -> None:
        mods = event.modifiers()
        delta = event.angleDelta().y()
        if mods & Qt.KeyboardModifier.ControlModifier and delta:
            self._opacity_val = max(0.2, min(1.0, self._opacity_val + (0.05 if delta > 0 else -0.05)))
            self.setWindowOpacity(self._opacity_val)
            event.accept()
            return
        if mods & Qt.KeyboardModifier.AltModifier and delta:
            self._font_pt = max(9, min(28, self._font_pt + (1 if delta > 0 else -1)))
            self._apply_note_theme()
            event.accept()
            return
        super().wheelEvent(event)

    def mousePressEvent(self, event: QMouseEvent) -> None:
        if event.button() == Qt.MouseButton.LeftButton and event.position().y() <= 30:
            self._drag_offset = event.globalPosition().toPoint() - self.frameGeometry().topLeft()
            event.accept()
            return
        super().mousePressEvent(event)

    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        if self._drag_offset is not None and (event.buttons() & Qt.MouseButton.LeftButton):
            self.move(event.globalPosition().toPoint() - self._drag_offset)
            event.accept()
            return
        super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        self._drag_offset = None
        super().mouseReleaseEvent(event)

    def keyPressEvent(self, event: QKeyEvent) -> None:
        if event.key() == Qt.Key.Key_Escape:
            self.close()
            return
        super().keyPressEvent(event)

    def closeEvent(self, event) -> None:
        self.closed.emit(self)
        super().closeEvent(event)
