"""Mac-style two-column dark frosted glass preferences dialog."""

from __future__ import annotations

import tempfile
from pathlib import Path

from PySide6.QtCore import QPointF, QSize, Qt, Signal
from PySide6.QtGui import QColor, QFont, QPainter, QPen, QPixmap
from PySide6.QtWidgets import (
    QCheckBox,
    QColorDialog,
    QComboBox,
    QDialog,
    QDoubleSpinBox,
    QFrame,
    QHBoxLayout,
    QLabel,
    QPlainTextEdit,
    QPushButton,
    QScrollArea,
    QSlider,
    QSpinBox,
    QStackedWidget,
    QVBoxLayout,
    QWidget,
)

from .. import __version__
from ..core.config import (
    AppConfig,
    DoubleClickAction,
    OpeningMode,
    SortMode,
    WindowStrategy,
)
from ..core.updater import CURRENT_RELEASE_NOTES
from ..core.win_integration import (
    apply_windows_dwm_style,
    get_default_viewer_status,
    is_context_menu_registered,
    register_context_menu_and_openwith,
    register_file_associations,
    unregister_context_menu_and_openwith,
)
from .theme import SmoothButton, get_app_icon, get_icon


def _ensure_settings_qss_glyphs() -> tuple[str, str]:
    cache_dir = Path(tempfile.gettempdir()) / "WhiteSeeUiCache"
    cache_dir.mkdir(parents=True, exist_ok=True)
    chk_path = cache_dir / "check_white_24_v1.png"
    arr_path = cache_dir / "chevron_down_20_v1.png"
    if not chk_path.exists():
        pm = get_icon("check", "#FFFFFF", 14).pixmap(QSize(24, 24))
        pm.save(str(chk_path))
    if not arr_path.exists():
        pm = QPixmap(20, 20)
        pm.fill(Qt.GlobalColor.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setPen(QPen(QColor("#CBD5E1"), 2.1, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap, Qt.PenJoinStyle.RoundJoin))
        p.drawLine(QPointF(5.5, 8.0), QPointF(10.0, 12.5))
        p.drawLine(QPointF(10.0, 12.5), QPointF(14.5, 8.0))
        p.end()
        pm.save(str(arr_path))
    return chk_path.as_posix(), arr_path.as_posix()


class _SidebarCategoryButton(SmoothButton):
    """Mac-style responsive anti-aliased sidebar category button that never grays out on focus change."""

    def __init__(self, title: str, icon_name: str, parent: QWidget | None = None) -> None:
        super().__init__(
            title,
            parent,
            radius=8.0,
            bg=QColor(0, 0, 0, 0),
            hover_bg=QColor(255, 255, 255, 16),
            pressed_bg=QColor(255, 255, 255, 26),
            border=None,
            text_color=QColor("#CBD5E1"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=13,
            font_weight=QFont.Weight.Normal,
            pad_x=11,
            pad_y=6,
            align_left=True,
            icon_gap=8,
        )
        self._icon_name = icon_name
        self._selected = False
        self.setFixedHeight(34)
        self.setIconSize(QSize(15, 15))
        self.set_selected(False)

    def set_selected(self, selected: bool) -> None:
        self._selected = bool(selected)
        self.setIcon(get_icon(self._icon_name, "#60A5FA" if selected else "#94A3B8", 15))
        if selected:
            self.set_palette(
                bg=QColor(10, 132, 255, 58),
                hover_bg=QColor(10, 132, 255, 72),
                pressed_bg=QColor(10, 132, 255, 86),
                border=QColor(10, 132, 255, 96),
                hover_border=QColor(10, 132, 255, 118),
                text_color=QColor("#F8FAFC"),
                hover_text_color=QColor("#FFFFFF"),
                font_weight=QFont.Weight.DemiBold,
            )
        else:
            self.set_palette(
                bg=QColor(0, 0, 0, 0),
                hover_bg=QColor(255, 255, 255, 16),
                pressed_bg=QColor(255, 255, 255, 26),
                border=None,
                hover_border=None,
                text_color=QColor("#CBD5E1"),
                hover_text_color=QColor("#FFFFFF"),
                font_weight=QFont.Weight.Normal,
            )


class SettingsDialog(QDialog):
    """Mac-style two-column obsidian frosted glass preferences window."""

    settings_applied = Signal()

    _CATEGORIES: list[tuple[str, str, str, str]] = [
        ("appearance", "外观与画布", "image", "毛玻璃质感、画布底色与透明区域显示"),
        ("bars", "工具栏与边栏", "filmstrip", "看图时自动隐藏控制栏、缩略图条记忆与高度"),
        ("browsing", "浏览与窗口", "window_mode", "多窗口打开方式、窗口策略、鼠标交互与排序"),
        ("slideshow", "幻灯片", "slideshow", "幻灯片自动切换间隔与浏览控制"),
        ("pins", "贴图与快捷键", "pin", "全局剪贴板贴图快捷键与看图/视频快捷键速查"),
        ("associations", "文件关联", "folder", "选择双击图片与视频时默认使用 WhiteSee 打开"),
        ("updates", "软件更新", "update", "检查新版本、查看本次更新内容与更新提醒偏好"),
        ("about", "关于 WhiteSee", "info", "当前版本与支持格式范围"),
    ]

    def __init__(self, config: AppConfig, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._cfg = config
        self.setWindowTitle("WhiteSee 偏好设置")
        self.setWindowIcon(get_app_icon(64))
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.resize(820, 620)
        self.setMinimumSize(740, 540)
        chk_url, arr_url = _ensure_settings_qss_glyphs()
        self.setStyleSheet(
            f"""
            QDialog {{
                background: transparent;
                color: #EAECEF;
            }}
            QWidget#SidebarRail {{
                background-color: rgba(7, 8, 12, 148);
                border-right: 1px solid rgba(255, 255, 255, 24);
            }}
            QWidget#HeaderBar {{
                background: transparent;
                border-bottom: 1px solid rgba(255, 255, 255, 22);
            }}
            QWidget#FooterBar {{
                background: transparent;
                border-top: 1px solid rgba(255, 255, 255, 22);
            }}
            QLabel#GroupTitle {{
                font-size: 12px;
                font-weight: 600;
                color: #93C5FD;
                margin-top: 2px;
                background: transparent;
            }}
            QWidget#Card {{
                background-color: rgba(255, 255, 255, 11);
                border: 1px solid rgba(255, 255, 255, 20);
                border-radius: 12px;
            }}
            QCheckBox {{
                font-size: 13px;
                color: #E2E8F0;
                spacing: 8px;
                background: transparent;
            }}
            QCheckBox::indicator {{
                width: 16px; height: 16px; border-radius: 4px;
                border: 1px solid rgba(255, 255, 255, 72);
                background: rgba(255, 255, 255, 12);
            }}
            QCheckBox::indicator:checked {{
                background: #0A84FF;
                border: 1px solid #0A84FF;
                image: url({chk_url});
            }}
            QComboBox {{
                background-color: rgba(255, 255, 255, 16);
                border: 1px solid rgba(255, 255, 255, 26);
                border-radius: 7px;
                padding: 5px 28px 5px 10px;
                color: #F0F2F5;
                font-size: 13px;
            }}
            QComboBox:hover {{
                background-color: rgba(255, 255, 255, 24);
                border: 1px solid rgba(255, 255, 255, 42);
            }}
            QComboBox::drop-down {{
                subcontrol-origin: padding;
                subcontrol-position: top right;
                width: 24px;
                border: none;
            }}
            QComboBox::down-arrow {{
                image: url({arr_url});
                width: 11px;
                height: 11px;
            }}
            QComboBox QAbstractItemView {{
                background-color: #1D1F27;
                border: 1px solid rgba(255, 255, 255, 28);
                border-radius: 8px;
                padding: 4px;
                selection-background-color: #0A84FF;
                selection-color: #FFFFFF;
                color: #EAECEF;
                outline: 0;
            }}
            QDoubleSpinBox, QSpinBox {{
                background: rgba(255, 255, 255, 16);
                border: 1px solid rgba(255, 255, 255, 24);
                border-radius: 7px;
                padding: 4px 8px;
                color: #F8FAFC;
                font-size: 13px;
            }}
            """
        )

        outer = QHBoxLayout(self)
        outer.setContentsMargins(0, 0, 0, 0)
        outer.setSpacing(0)

        # --- Left Navigation Sidebar ---
        sidebar = QWidget()
        sidebar.setObjectName("SidebarRail")
        sidebar.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        sidebar.setFixedWidth(204)
        sb_lay = QVBoxLayout(sidebar)
        sb_lay.setContentsMargins(12, 18, 12, 14)
        sb_lay.setSpacing(4)

        sb_top = QHBoxLayout()
        sb_top.setContentsMargins(8, 0, 4, 10)
        sb_top.setSpacing(8)
        sb_ico = QLabel()
        sb_ico.setPixmap(get_icon("settings", "#F1F5F9", 18).pixmap(18, 18))
        sb_title = QLabel("设置")
        sb_title.setStyleSheet("font-size: 18px; font-weight: 700; color: #F8FAFC; background: transparent;")
        sb_top.addWidget(sb_ico)
        sb_top.addWidget(sb_title)
        sb_top.addStretch(1)
        sb_lay.addLayout(sb_top)

        self._nav_buttons: list[_SidebarCategoryButton] = []
        for idx, (_key, title, icon_name, _sub) in enumerate(self._CATEGORIES):
            btn = _SidebarCategoryButton("  " + title, icon_name)
            btn.clicked.connect(lambda _c=False, i=idx: self._select_category(i))
            self._nav_buttons.append(btn)
            sb_lay.addWidget(btn)

        sb_lay.addStretch(1)
        lbl_ver = QLabel(f"WhiteSee v{__version__}")
        lbl_ver.setStyleSheet("font-size: 11px; color: rgba(148, 163, 184, 175); padding-left: 8px; background: transparent;")
        sb_lay.addWidget(lbl_ver)
        outer.addWidget(sidebar)

        # --- Right Content Pane ---
        right = QWidget()
        right.setStyleSheet("background: transparent;")
        r_lay = QVBoxLayout(right)
        r_lay.setContentsMargins(0, 0, 0, 0)
        r_lay.setSpacing(0)

        hdr = QWidget()
        hdr.setObjectName("HeaderBar")
        hdr.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        hdr_lay = QHBoxLayout(hdr)
        hdr_lay.setContentsMargins(24, 18, 22, 14)
        hdr_col = QVBoxLayout()
        hdr_col.setSpacing(3)
        self._lbl_cat_title = QLabel("")
        self._lbl_cat_title.setStyleSheet("font-size: 18px; font-weight: 700; color: #F8FAFC; background: transparent;")
        self._lbl_cat_sub = QLabel("")
        self._lbl_cat_sub.setStyleSheet("font-size: 12px; color: #94A3B8; background: transparent;")
        hdr_col.addWidget(self._lbl_cat_title)
        hdr_col.addWidget(self._lbl_cat_sub)
        hdr_lay.addLayout(hdr_col, 1)
        r_lay.addWidget(hdr)

        self.stack = QStackedWidget()
        self.stack.setStyleSheet("background: transparent;")
        self.stack.addWidget(self._wrap_scroll(self._build_appearance_page()))
        self.stack.addWidget(self._wrap_scroll(self._build_bars_page()))
        self.stack.addWidget(self._wrap_scroll(self._build_browsing_page()))
        self.stack.addWidget(self._wrap_scroll(self._build_slideshow_page()))
        self.stack.addWidget(self._wrap_scroll(self._build_pins_shortcuts_page()))
        self.stack.addWidget(self._wrap_scroll(self._build_associations_page()))
        self.stack.addWidget(self._wrap_scroll(self._build_updates_page()))
        self.stack.addWidget(self._wrap_scroll(self._build_about_page()))
        r_lay.addWidget(self.stack, 1)

        foot = QWidget()
        foot.setObjectName("FooterBar")
        foot.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        f_lay = QHBoxLayout(foot)
        f_lay.setContentsMargins(22, 12, 22, 14)
        f_lay.addStretch(1)

        btn_cancel = SmoothButton(
            "取消",
            radius=8.0,
            bg=QColor(255, 255, 255, 15),
            hover_bg=QColor(255, 255, 255, 28),
            pressed_bg=QColor(255, 255, 255, 42),
            border=QColor(255, 255, 255, 24),
            text_color=QColor("#E2E8F0"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=13,
            font_weight=QFont.Weight.Normal,
            pad_x=18,
            pad_y=7,
        )
        btn_cancel.clicked.connect(self.reject)

        btn_save = SmoothButton(
            "保存并应用",
            radius=8.0,
            bg=QColor("#0A84FF"),
            hover_bg=QColor("#1E90FF"),
            pressed_bg=QColor("#0070E0"),
            text_color=QColor("#FFFFFF"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=13,
            font_weight=QFont.Weight.DemiBold,
            pad_x=20,
            pad_y=7,
        )
        btn_save.clicked.connect(self._save)

        f_lay.addWidget(btn_cancel)
        f_lay.addWidget(btn_save)
        r_lay.addWidget(foot)

        outer.addWidget(right, 1)

        self._select_category(0)
        self._refresh_reg_status()
        self._refresh_update_status()

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setCompositionMode(QPainter.CompositionMode.CompositionMode_Source)
        frosted = self.chk_frosted.isChecked() if hasattr(self, "chk_frosted") else self._cfg.enable_frosted_glass
        col = QColor(10, 11, 15, 206) if frosted else QColor(16, 17, 22, 255)
        p.fillRect(self.rect(), col)

    def showEvent(self, event) -> None:
        super().showEvent(event)
        apply_windows_dwm_style(
            int(self.winId()),
            rounded=True,
            backdrop="acrylic" if self.chk_frosted.isChecked() else "none",
        )

    def _select_category(self, index: int) -> None:
        idx = max(0, min(len(self._CATEGORIES) - 1, int(index)))
        self.stack.setCurrentIndex(idx)
        for i, btn in enumerate(self._nav_buttons):
            btn.set_selected(i == idx)
        _key, title, _ico, sub = self._CATEGORIES[idx]
        self._lbl_cat_title.setText(title)
        self._lbl_cat_sub.setText(sub)

    @staticmethod
    def _wrap_scroll(content: QWidget) -> QScrollArea:
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        scroll.setStyleSheet("background: transparent;")
        scroll.setWidget(content)
        return scroll

    @staticmethod
    def _new_page() -> tuple[QWidget, QVBoxLayout]:
        w = QWidget()
        w.setStyleSheet("background: transparent;")
        lay = QVBoxLayout(w)
        lay.setContentsMargins(24, 18, 22, 20)
        lay.setSpacing(12)
        return w, lay

    @staticmethod
    def _section(title: str) -> QLabel:
        lbl = QLabel(title)
        lbl.setObjectName("GroupTitle")
        return lbl

    @staticmethod
    def _card() -> tuple[QWidget, QVBoxLayout]:
        w = QWidget()
        w.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        w.setObjectName("Card")
        lay = QVBoxLayout(w)
        lay.setContentsMargins(15, 13, 15, 13)
        lay.setSpacing(10)
        return w, lay

    @staticmethod
    def _row(label: str, widget: QWidget) -> QHBoxLayout:
        r = QHBoxLayout()
        lbl = QLabel(label)
        lbl.setStyleSheet("font-size: 13px; color: #E2E8F0; background: transparent;")
        r.addWidget(lbl)
        r.addStretch(1)
        r.addWidget(widget)
        return r

    @staticmethod
    def _hint(text: str) -> QLabel:
        lbl = QLabel(text)
        lbl.setWordWrap(True)
        lbl.setStyleSheet("font-size: 11.5px; color: rgba(148, 163, 184, 210); background: transparent;")
        return lbl

    @staticmethod
    def _sec_btn_qss(padding: str = "6px 11px", font_size: int = 12, danger: bool = False) -> str:
        hover = "background: rgba(239, 68, 68, 185); color: #FFF;" if danger else "background: rgba(255,255,255,28); color: #FFF;"
        return (
            f"QPushButton {{ background: rgba(255,255,255,15); border: 1px solid rgba(255,255,255,24); "
            f"border-radius: 8px; padding: {padding}; font-size: {font_size}px; color: #E2E8F0; }}"
            f"QPushButton:hover {{ {hover} }}"
        )

    # ------------------------------------------------------------------
    # Page 1: Appearance & Canvas
    # ------------------------------------------------------------------
    def _build_appearance_page(self) -> QWidget:
        page, p_lay = self._new_page()

        p_lay.addWidget(self._section("毛玻璃与透明质感"))
        c_glass, c_g_lay = self._card()
        self.chk_frosted = QCheckBox("启用 Mac 风格暗黑曜石毛玻璃窗体（Windows 11 / 10 Acrylic）")
        self.chk_frosted.setChecked(self._cfg.enable_frosted_glass)
        self.chk_frosted.toggled.connect(self._on_frosted_toggled)
        c_g_lay.addWidget(self.chk_frosted)

        op_box = QWidget()
        op_box.setStyleSheet("background: transparent;")
        op_lay = QHBoxLayout(op_box)
        op_lay.setContentsMargins(0, 0, 0, 0)
        op_lay.setSpacing(10)
        self.slider_opacity = QSlider(Qt.Orientation.Horizontal)
        self.slider_opacity.setRange(150, 255)
        self.slider_opacity.setValue(max(150, min(255, int(self._cfg.background_opacity))))
        self.slider_opacity.setFixedWidth(165)
        self.lbl_opacity = QLabel()
        self.lbl_opacity.setFixedWidth(44)
        self.lbl_opacity.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        self.lbl_opacity.setStyleSheet("font-size: 12px; color: #93C5FD; font-family: Consolas, monospace; background: transparent;")
        self.slider_opacity.valueChanged.connect(self._update_opacity_label)
        self._update_opacity_label(self.slider_opacity.value())
        op_lay.addWidget(self.slider_opacity)
        op_lay.addWidget(self.lbl_opacity)
        c_g_lay.addLayout(self._row("画布毛玻璃不透明度（深灰主题生效）", op_box))
        c_g_lay.addWidget(self._hint("提示：开启后主窗体、欢迎卡片、上下浮动栏和设置页面呈现统一低反差黑曜石毛玻璃通透效果。"))
        p_lay.addWidget(c_glass)

        p_lay.addWidget(self._section("画布底色与透明图片显示"))
        c_bg, c_bg_lay = self._card()
        self._custom_bg_color = self._cfg.custom_canvas_color or "#202124"
        bg_box = QWidget()
        bg_box.setStyleSheet("background: transparent;")
        bg_lay = QHBoxLayout(bg_box)
        bg_lay.setContentsMargins(0, 0, 0, 0)
        bg_lay.setSpacing(6)
        self.cmb_bg = QComboBox()
        for lbl, val in (
            ("黑曜石深灰（默认）", "dark"),
            ("浅灰 (#EAECEF)", "light"),
            ("自定义纯色", "custom"),
        ):
            self.cmb_bg.addItem(lbl, val)
        self.cmb_bg.setCurrentIndex({"dark": 0, "light": 1, "custom": 2}.get(self._cfg.canvas_bg_mode, 0))
        self.btn_bg_color = SmoothButton(
            "选色…",
            radius=7.0,
            font_size=12,
            font_weight=QFont.Weight.DemiBold,
            pad_x=8,
            pad_y=4,
        )
        self.btn_bg_color.setFixedSize(68, max(30, self.cmb_bg.sizeHint().height()))
        self._refresh_bg_swatch()
        self.btn_bg_color.clicked.connect(self._pick_custom_bg_color)
        bg_lay.addWidget(self.cmb_bg)
        bg_lay.addWidget(self.btn_bg_color)
        c_bg_lay.addLayout(self._row("画布背景底色", bg_box))

        self.chk_checker = QCheckBox("透明图片（PNG / WebP / SVG）背后显示棋盘格")
        self.chk_checker.setChecked(self._cfg.show_checkerboard)
        c_bg_lay.addWidget(self.chk_checker)

        chk_box = QWidget()
        chk_box.setStyleSheet("background: transparent;")
        chk_lay = QHBoxLayout(chk_box)
        chk_lay.setContentsMargins(0, 0, 0, 0)
        chk_lay.setSpacing(6)
        self.cmb_checker_tone = QComboBox()
        for lbl, val in (("柔和浅灰", "soft"), ("柔和深灰", "graphite"), ("经典对比", "classic")):
            self.cmb_checker_tone.addItem(lbl, val)
        self.cmb_checker_tone.setCurrentIndex({"soft": 0, "graphite": 1, "classic": 2}.get(self._cfg.checker_tone, 0))
        self.cmb_checker_size = QComboBox()
        for lbl, val in (("小 (8 px)", 8), ("中 (12 px)", 12), ("大 (18 px)", 18)):
            self.cmb_checker_size.addItem(lbl, val)
        self.cmb_checker_size.setCurrentIndex({8: 0, 12: 1, 18: 2}.get(self._cfg.checker_size, 1))
        chk_lay.addWidget(self.cmb_checker_tone)
        chk_lay.addWidget(self.cmb_checker_size)
        c_bg_lay.addLayout(self._row("透明棋盘格配色与格子大小", chk_box))
        p_lay.addWidget(c_bg)
        p_lay.addStretch(1)
        return page

    # ------------------------------------------------------------------
    # Page 2: Toolbars & Filmstrip Memory
    # ------------------------------------------------------------------
    def _build_bars_page(self) -> QWidget:
        page, p_lay = self._new_page()

        p_lay.addWidget(self._section("工具栏自动隐藏"))
        c1, c1_lay = self._card()
        self.cmb_toolbar = QComboBox()
        self.cmb_toolbar.addItem("自动隐藏（鼠标移动时显示，Tab 临时固定）", True)
        self.cmb_toolbar.addItem("始终显示（一直在）", False)
        self.cmb_toolbar.setCurrentIndex(0 if self._cfg.auto_hide_ui else 1)
        c1_lay.addLayout(self._row("底部工具栏显示模式", self.cmb_toolbar))
        self.chk_auto_hide_video = QCheckBox("播放视频时自动隐藏控制栏（鼠标静止 1.8 秒后淡出，暂停或移入即现）")
        self.chk_auto_hide_video.setChecked(bool(self._cfg.auto_hide_video_controls))
        c1_lay.addWidget(self.chk_auto_hide_video)
        c1_lay.addWidget(self._hint("在看图窗口按 Tab 可临时固定上下栏与视频条，再按一次恢复自动隐藏。"))
        p_lay.addWidget(c1)

        p_lay.addWidget(self._section("底部缩略图胶片条（记住上次状态）"))
        c2, c2_lay = self._card()
        self.chk_show_filmstrip = QCheckBox("开启底部缩略图胶片条（与按钮状态同步记住，下次打开自动显示）")
        self.chk_show_filmstrip.setChecked(self._cfg.show_filmstrip)
        c2_lay.addWidget(self.chk_show_filmstrip)

        self.spin_filmstrip_size = QSpinBox()
        self.spin_filmstrip_size.setRange(44, 160)
        self.spin_filmstrip_size.setSingleStep(4)
        self.spin_filmstrip_size.setSuffix(" px")
        self.spin_filmstrip_size.setValue(max(44, min(160, int(self._cfg.filmstrip_thumb_size))))
        c2_lay.addLayout(self._row("底部缩略图尺寸（也可直接在条上 Ctrl+滚轮调节）", self.spin_filmstrip_size))
        p_lay.addWidget(c2)
        p_lay.addStretch(1)
        return page

    # ------------------------------------------------------------------
    # Page 3: Browsing, Multi-Window & Folder Sorting
    # ------------------------------------------------------------------
    def _build_browsing_page(self) -> QWidget:
        page, p_lay = self._new_page()

        p_lay.addWidget(self._section("多窗口与打开方式"))
        cw, cw_lay = self._card()

        self.cmb_opening = QComboBox()
        self._opening_keys = list(OpeningMode.LABELS.keys())
        for k in self._opening_keys:
            self.cmb_opening.addItem(OpeningMode.LABELS[k], k)
        if self._cfg.opening_mode in self._opening_keys:
            self.cmb_opening.setCurrentIndex(self._opening_keys.index(self._cfg.opening_mode))
        cw_lay.addLayout(self._row("打开其他图片/文件夹时", self.cmb_opening))
        cw_lay.addWidget(
            self._hint("默认「不同文件夹新建窗口」：同文件夹图片复用当前窗口，打开其他文件夹媒体时自动新建一个 WhiteSee 窗口。")
        )

        self.cmb_strategy = QComboBox()
        self._strategy_keys = list(WindowStrategy.LABELS.keys())
        for k in self._strategy_keys:
            self.cmb_strategy.addItem(WindowStrategy.LABELS[k], k)
        if self._cfg.window_strategy in self._strategy_keys:
            self.cmb_strategy.setCurrentIndex(self._strategy_keys.index(self._cfg.window_strategy))
        cw_lay.addLayout(self._row("打开图片窗口适应策略", self.cmb_strategy))
        p_lay.addWidget(cw)

        p_lay.addWidget(self._section("鼠标与缩放操作"))
        cm, cm_lay = self._card()

        self.cmb_dblclick = QComboBox()
        self._dbl_keys = list(DoubleClickAction.LABELS.keys())
        for k in self._dbl_keys:
            self.cmb_dblclick.addItem(DoubleClickAction.LABELS[k], k)
        if self._cfg.double_click_action in self._dbl_keys:
            self.cmb_dblclick.setCurrentIndex(self._dbl_keys.index(self._cfg.double_click_action))
        cm_lay.addLayout(self._row("双击图片默认行为", self.cmb_dblclick))

        self.cmb_wheel = QComboBox()
        self.cmb_wheel.addItem("缩放图片（Shift + 滚轮切换）", "zoom")
        self.cmb_wheel.addItem("切换上下张（Ctrl + 滚轮缩放）", "navigate")
        self.cmb_wheel.setCurrentIndex(0 if self._cfg.wheel_action == "zoom" else 1)
        cm_lay.addLayout(self._row("鼠标滚轮默认行为", self.cmb_wheel))

        self.chk_filmstrip_wheel = QCheckBox("在缩略图区域使用鼠标滚轮前后滚动缩略图")
        self.chk_filmstrip_wheel.setChecked(self._cfg.filmstrip_wheel_scroll)
        cm_lay.addWidget(self.chk_filmstrip_wheel)

        self.cmb_pan = QComboBox()
        for lbl, val in (
            ("左键或中键（推荐，按住滚轮随时平移）", "both"),
            ("仅左键拖拽平移", "left"),
            ("仅中键（按住鼠标滚轮拖拽平移）", "middle"),
        ):
            self.cmb_pan.addItem(lbl, val)
        self.cmb_pan.setCurrentIndex({"both": 0, "left": 1, "middle": 2}.get(self._cfg.pan_button, 0))
        cm_lay.addLayout(self._row("放大后拖动大图按键", self.cmb_pan))

        self.chk_smooth_zoom = QCheckBox("开启滚轮丝滑缩放动画（关闭则为逐档瞬时缩放）")
        self.chk_smooth_zoom.setChecked(self._cfg.smooth_zoom)
        cm_lay.addWidget(self.chk_smooth_zoom)
        p_lay.addWidget(cm)

        p_lay.addWidget(self._section("文件夹排序与历史记录"))
        cf, cf_lay = self._card()

        self.cmb_sort = QComboBox()
        self._sort_keys = list(SortMode.LABELS.keys())
        for k in self._sort_keys:
            self.cmb_sort.addItem(SortMode.LABELS[k], k)
        if self._cfg.sort_mode in self._sort_keys:
            self.cmb_sort.setCurrentIndex(self._sort_keys.index(self._cfg.sort_mode))
        cf_lay.addLayout(self._row("默认排序方式", self.cmb_sort))

        self.chk_desc = QCheckBox("降序排列")
        self.chk_desc.setChecked(self._cfg.sort_descending)
        cf_lay.addWidget(self.chk_desc)

        self.chk_recursive = QCheckBox("递归浏览子文件夹内的图片与视频")
        self.chk_recursive.setChecked(self._cfg.recursive_scan)
        cf_lay.addWidget(self.chk_recursive)

        self.chk_confirm_del = QCheckBox("移至回收站前弹出确认提示")
        self.chk_confirm_del.setChecked(self._cfg.confirm_delete)
        cf_lay.addWidget(self.chk_confirm_del)

        recent_row = QHBoxLayout()
        recent_row.setSpacing(8)
        self.chk_recent = QCheckBox("开启「最近打开」记录（关闭时不读取与记录历史）")
        self.chk_recent.setChecked(self._cfg.enable_recent_files)
        recent_row.addWidget(self.chk_recent)
        recent_row.addStretch(1)

        self.btn_clear_recent = SmoothButton(
            "清空记录",
            radius=7.0,
            bg=QColor(239, 68, 68, 28),
            hover_bg=QColor(239, 68, 68, 56),
            pressed_bg=QColor(220, 38, 38, 86),
            border=QColor(239, 68, 68, 72),
            text_color=QColor("#FCA5A5"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=12,
            font_weight=QFont.Weight.Normal,
            pad_x=10,
            pad_y=4,
        )
        self.btn_clear_recent.clicked.connect(self._clear_recent_now)
        recent_row.addWidget(self.btn_clear_recent)
        cf_lay.addLayout(recent_row)
        p_lay.addWidget(cf)
        p_lay.addStretch(1)
        return page

    # ------------------------------------------------------------------
    # Page 4: Slideshow
    # ------------------------------------------------------------------
    def _build_slideshow_page(self) -> QWidget:
        page, p_lay = self._new_page()

        p_lay.addWidget(self._section("幻灯片播放设置"))
        c1, c1_lay = self._card()
        self.spin_slide = QDoubleSpinBox()
        self.spin_slide.setRange(0.5, 60.0)
        self.spin_slide.setSingleStep(0.5)
        self.spin_slide.setSuffix(" 秒")
        self.spin_slide.setValue(self._cfg.slideshow_interval_sec)
        c1_lay.addLayout(self._row("自动切换间隔", self.spin_slide))

        self.chk_loop = QCheckBox("翻至末尾时循环回到第一张")
        self.chk_loop.setChecked(self._cfg.loop_navigation)
        c1_lay.addWidget(self.chk_loop)

        c1_lay.addWidget(self._hint("看图时按 S 开始或暂停幻灯片自动播放。"))
        p_lay.addWidget(c1)
        p_lay.addStretch(1)
        return page

    # ------------------------------------------------------------------
    # Page 5: Pins & Shortcuts
    # ------------------------------------------------------------------
    def _build_pins_shortcuts_page(self) -> QWidget:
        page, p_lay = self._new_page()

        p_lay.addWidget(self._section("全局贴图热键"))
        c1, c1_lay = self._card()
        self.chk_global_hotkey = QCheckBox(
            "开启全局快捷键 (Ctrl+Alt+N)：任意界面一键将剪贴板钉为桌面贴图或便签"
        )
        self.chk_global_hotkey.setChecked(self._cfg.global_hotkey_enabled)
        c1_lay.addWidget(self.chk_global_hotkey)
        p_lay.addWidget(c1)

        p_lay.addWidget(self._section("常用快捷键速查"))
        c2, c2_lay = self._card()
        shortcuts = [
            ("← / →  或  A / D", "上一张 / 下一张图片或视频"),
            ("滚轮  或  按住中键拖动", "平滑缩放 / 任意模式按住滚轮拖拽平移"),
            ("1  /  0", "实际大小 100% / 适应窗口"),
            ("Space  /  [  /  ]", "播放暂停视频或动图 / 上一帧 / 下一帧"),
            ("Shift + ← / →", "视频后退 1 秒 / 前进 1 秒"),
            ("C  /  Enter  /  Esc", "进入裁剪与去透明边 / 应用裁剪 / 取消"),
            ("L / R / H / V / Ctrl+Z", "旋转 90° / 水平垂直镜像 / 撤销编辑"),
            ("Ctrl+S / Ctrl+Shift+S", "导出副本 / 批量转换与缩放"),
            ("Ctrl+N", "新建独立看图窗口"),
            ("P / Ctrl+Alt+N", "当前图钉到桌面 / 全局剪贴板贴图或便签"),
            ("O  /  I  /  T  /  G", "离线 OCR / 媒体与 EXIF / 胶片条 / 网格画廊"),
            ("Tab  /  F  /  F11", "临时固定工具栏 / 沉浸式全屏"),
            ("Delete  /  Esc", "移至回收站 / 退出全屏或关闭窗口"),
        ]
        for key, desc in shortcuts:
            r = QHBoxLayout()
            lk = QLabel(key)
            lk.setFixedWidth(156)
            lk.setStyleSheet("font-size: 12px; font-weight: 600; color: #93C5FD; background: transparent;")
            ld = QLabel(desc)
            ld.setStyleSheet("font-size: 12px; color: #CBD5E1; background: transparent;")
            r.addWidget(lk)
            r.addWidget(ld, 1)
            c2_lay.addLayout(r)
        p_lay.addWidget(c2)
        p_lay.addStretch(1)
        return page

    # ------------------------------------------------------------------
    # Page 6: File Associations
    # ------------------------------------------------------------------
    def _build_associations_page(self) -> QWidget:
        page, p_lay = self._new_page()

        p_lay.addWidget(self._section("格式关联与默认看图软件（无需管理员权限）"))
        c3, c3_lay = self._card()

        self.lbl_reg_status = QLabel()
        self.lbl_reg_status.setWordWrap(True)
        self.lbl_reg_status.setStyleSheet("font-size: 12.5px; color: #94A3B8; background: transparent;")
        c3_lay.addWidget(self.lbl_reg_status)

        reg_row = QHBoxLayout()
        reg_row.setSpacing(8)
        self.btn_assoc_mgr = SmoothButton(
            "选择格式并设为系统默认…",
            radius=8.0,
            bg=QColor("#0A84FF"),
            hover_bg=QColor("#1E90FF"),
            pressed_bg=QColor("#0070E0"),
            text_color=QColor("#FFFFFF"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=12,
            font_weight=QFont.Weight.DemiBold,
            pad_x=14,
            pad_y=7,
        )
        self.btn_assoc_mgr.clicked.connect(self._open_assoc_dialog)

        self.btn_reg = SmoothButton(
            "一键加入打开方式",
            radius=8.0,
            bg=QColor(255, 255, 255, 15),
            hover_bg=QColor(255, 255, 255, 28),
            pressed_bg=QColor(255, 255, 255, 42),
            border=QColor(255, 255, 255, 24),
            text_color=QColor("#E2E8F0"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=12,
            font_weight=QFont.Weight.Normal,
            pad_x=12,
            pad_y=7,
        )
        self.btn_reg.clicked.connect(self._do_register)

        self.btn_unreg = SmoothButton(
            "取消关联",
            radius=8.0,
            bg=QColor(239, 68, 68, 28),
            hover_bg=QColor(239, 68, 68, 56),
            pressed_bg=QColor(220, 38, 38, 86),
            border=QColor(239, 68, 68, 72),
            text_color=QColor("#FCA5A5"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=12,
            font_weight=QFont.Weight.Normal,
            pad_x=11,
            pad_y=7,
        )
        self.btn_unreg.clicked.connect(self._do_unregister)

        reg_row.addWidget(self.btn_assoc_mgr)
        reg_row.addWidget(self.btn_reg)
        reg_row.addWidget(self.btn_unreg)
        reg_row.addStretch(1)
        c3_lay.addLayout(reg_row)

        c3_lay.addWidget(
            self._hint("提示：软件首次运行会自动将当前路径加入「打开方式」；点击蓝色按钮可勾选具体格式并打开系统默认确认页。")
        )
        p_lay.addWidget(c3)
        p_lay.addStretch(1)
        return page

    # ------------------------------------------------------------------
    # Page 7: Software Updates
    # ------------------------------------------------------------------
    def _build_updates_page(self) -> QWidget:
        page, p_lay = self._new_page()

        p_lay.addWidget(self._section("更新提醒设置"))
        c1, c1_lay = self._card()
        self.lbl_update_status = QLabel()
        self.lbl_update_status.setWordWrap(True)
        self.lbl_update_status.setStyleSheet("font-size: 12.5px; color: #94A3B8; background: transparent;")
        c1_lay.addWidget(self.lbl_update_status)

        self.chk_auto_update = QCheckBox("自动检查更新（启动时后台检测 GitHub 新版本）")
        self.chk_auto_update.setChecked(self._cfg.auto_check_updates)
        self.chk_auto_update.toggled.connect(lambda _v: self._refresh_update_status())
        c1_lay.addWidget(self.chk_auto_update)

        self.chk_mute_updates = QCheckBox("不提示更新（关闭自动更新弹窗提醒，仍可手动检查）")
        self.chk_mute_updates.setChecked(self._cfg.mute_update_prompts)
        self.chk_mute_updates.toggled.connect(lambda _v: self._refresh_update_status())
        c1_lay.addWidget(self.chk_mute_updates)

        upd_btn_row = QHBoxLayout()
        upd_btn_row.setSpacing(8)
        self.btn_check_update = SmoothButton(
            "检查更新…",
            radius=7.0,
            bg=QColor("#0A84FF"),
            hover_bg=QColor("#1E90FF"),
            pressed_bg=QColor("#0070E0"),
            text_color=QColor("#FFFFFF"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=12,
            font_weight=QFont.Weight.DemiBold,
            pad_x=12,
            pad_y=6,
        )
        self.btn_check_update.clicked.connect(self._check_update_now)

        self.btn_whats_new = SmoothButton(
            "弹出更新内容窗口",
            radius=7.0,
            bg=QColor(255, 255, 255, 15),
            hover_bg=QColor(255, 255, 255, 28),
            pressed_bg=QColor(255, 255, 255, 42),
            border=QColor(255, 255, 255, 24),
            text_color=QColor("#E2E8F0"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=12,
            font_weight=QFont.Weight.Normal,
            pad_x=10,
            pad_y=6,
        )
        self.btn_whats_new.clicked.connect(self._show_whats_new)

        self.btn_reset_ignored = SmoothButton(
            "恢复已忽略版本",
            radius=7.0,
            bg=QColor(255, 255, 255, 15),
            hover_bg=QColor(255, 255, 255, 28),
            pressed_bg=QColor(255, 255, 255, 42),
            border=QColor(255, 255, 255, 24),
            text_color=QColor("#E2E8F0"),
            hover_text_color=QColor("#FFFFFF"),
            font_size=12,
            font_weight=QFont.Weight.Normal,
            pad_x=10,
            pad_y=6,
        )
        self.btn_reset_ignored.clicked.connect(self._reset_ignored_version)

        upd_btn_row.addWidget(self.btn_check_update)
        upd_btn_row.addWidget(self.btn_whats_new)
        upd_btn_row.addWidget(self.btn_reset_ignored)
        upd_btn_row.addStretch(1)
        c1_lay.addLayout(upd_btn_row)
        p_lay.addWidget(c1)

        p_lay.addWidget(self._section(f"WhiteSee v{__version__} 本次更新内容"))
        c2, c2_lay = self._card()
        notes = QPlainTextEdit(CURRENT_RELEASE_NOTES.strip())
        notes.setReadOnly(True)
        notes.setMinimumHeight(175)
        notes.setStyleSheet(
            "QPlainTextEdit { background: rgba(0, 0, 0, 45); border: 1px solid rgba(255, 255, 255, 16); "
            "border-radius: 8px; padding: 8px; color: #CBD5E1; font-size: 12px; }"
        )
        c2_lay.addWidget(notes)
        p_lay.addWidget(c2)
        p_lay.addStretch(1)
        return page

    # ------------------------------------------------------------------
    # Page 8: About WhiteSee
    # ------------------------------------------------------------------
    def _build_about_page(self) -> QWidget:
        page, p_lay = self._new_page()

        hero = QHBoxLayout()
        hero.setSpacing(14)
        ico = QLabel()
        ico.setPixmap(get_app_icon(64).pixmap(64, 64))
        hero_col = QVBoxLayout()
        hero_col.setSpacing(4)
        t = QLabel("WhiteSee")
        t.setStyleSheet("font-size: 20px; font-weight: 700; color: #F8FAFC; background: transparent;")
        s = QLabel(f"v{__version__} · Windows 极简毛玻璃看图与多媒体浏览软件")
        s.setStyleSheet("font-size: 12.5px; color: #94A3B8; background: transparent;")
        hero_col.addWidget(t)
        hero_col.addWidget(s)
        hero.addWidget(ico)
        hero.addLayout(hero_col, 1)
        p_lay.addLayout(hero)

        p_lay.addWidget(self._section("支持格式与能力"))
        c1, c1_lay = self._card()
        c1_lay.addWidget(
            self._hint(
                "• 常见与专业图片：JPG、PNG、WebP、GIF/APNG 动图、HEIC/AVIF、SVG 矢量、PSD 设计稿及相机 RAW 格式。\n"
                "• 视频与实况照片：支持 Apple 实况照片 (.jpg/.heic + .mov) 与常见视频播放，支持苹果相册式拖拽展开进度条、实时画面预览、按帧/秒步进及截帧。\n"
                "• 效率工具：裁剪与去透明边、图片/视频/实况互转、桌面贴图与便签、Windows 离线 OCR 识别、多窗口协同看图。"
            )
        )
        p_lay.addWidget(c1)
        p_lay.addStretch(1)
        return page

    # ------------------------------------------------------------------
    # Dynamic Handlers & Save
    # ------------------------------------------------------------------
    def _on_frosted_toggled(self, checked: bool) -> None:
        self._update_opacity_label(self.slider_opacity.value())
        apply_windows_dwm_style(
            int(self.winId()),
            rounded=True,
            backdrop="acrylic" if checked else "none",
        )
        self.update()

    def _update_opacity_label(self, val: int) -> None:
        pct = int(round((val / 255.0) * 100.0))
        self.lbl_opacity.setText(f"{pct}%")

    def _refresh_reg_status(self) -> None:
        reg_ok, def_exts, _ = get_default_viewer_status()
        if def_exts and len(def_exts) >= 4:
            self.lbl_reg_status.setText(f"当前状态：✅ 已关联并设为默认看图软件（{', '.join(def_exts)} 等）")
            self.lbl_reg_status.setStyleSheet("font-size: 12px; color: #4ADE80; background: transparent;")
        elif reg_ok or is_context_menu_registered():
            self.lbl_reg_status.setText("当前状态：✅ 已注册到右键菜单与「打开方式」（点击上方蓝钮可设为系统默认）")
            self.lbl_reg_status.setStyleSheet("font-size: 12px; color: #FDE047; background: transparent;")
        else:
            self.lbl_reg_status.setText("当前状态：未注册")
            self.lbl_reg_status.setStyleSheet("font-size: 12px; color: #94A3B8; background: transparent;")

    def _open_assoc_dialog(self) -> None:
        from .assoc_dialog import FileAssociationDialog

        dlg = FileAssociationDialog(self._cfg, self)
        dlg.exec()
        self._refresh_reg_status()

    def _do_register(self) -> None:
        ok, msg = register_file_associations(set_default_progid=True, open_windows_default_ui=False)
        if ok:
            self._cfg.auto_register_openwith = True
        self._refresh_reg_status()
        self.lbl_reg_status.setText(("✅ " if ok else "❌ ") + msg)

    def _do_unregister(self) -> None:
        ok, msg = unregister_context_menu_and_openwith()
        if ok:
            self._cfg.auto_register_openwith = False
        self._refresh_reg_status()
        self.lbl_reg_status.setText(("✅ " if ok else "❌ ") + msg)

    def _refresh_bg_swatch(self) -> None:
        col = QColor(self._custom_bg_color)
        if not col.isValid():
            col = QColor("#202124")
        lum = 0.299 * col.red() + 0.587 * col.green() + 0.114 * col.blue()
        fg = QColor("#111216" if lum > 150 else "#F8FAFC")
        hov = col.lighter(112) if lum < 210 else col.darker(108)
        prs = col.darker(112)
        self.btn_bg_color.set_palette(
            bg=col,
            hover_bg=hov,
            pressed_bg=prs,
            border=QColor(255, 255, 255, 48),
            hover_border=QColor(255, 255, 255, 92),
            text_color=fg,
            hover_text_color=fg,
        )

    def _pick_custom_bg_color(self) -> None:
        chosen = QColorDialog.getColor(QColor(self._custom_bg_color), self, "选择画布背景颜色")
        if chosen.isValid():
            self._custom_bg_color = chosen.name()
            self._refresh_bg_swatch()
            self.cmb_bg.setCurrentIndex(2)

    def _clear_recent_now(self) -> None:
        self._cfg.recent_files = []
        self.btn_clear_recent.setText("已清空")
        self.btn_clear_recent.setEnabled(False)

    def _refresh_update_status(self) -> None:
        ignored = self._cfg.ignored_update_version
        parts = [f"当前版本：v{__version__}"]
        if self.chk_mute_updates.isChecked():
            parts.append("已开启「不提示更新」")
        elif self.chk_auto_update.isChecked():
            parts.append("启动自动检查已开启")
        else:
            parts.append("启动自动检查已关闭")
        if ignored:
            parts.append(f"已忽略 v{ignored}")
        self.lbl_update_status.setText(" · ".join(parts))
        self.btn_reset_ignored.setVisible(bool(ignored))

    def _sync_update_prefs_from_dialog(self, auto_check: bool, mute_prompts: bool) -> None:
        self.chk_auto_update.blockSignals(True)
        self.chk_mute_updates.blockSignals(True)
        self.chk_auto_update.setChecked(auto_check)
        self.chk_mute_updates.setChecked(mute_prompts)
        self.chk_auto_update.blockSignals(False)
        self.chk_mute_updates.blockSignals(False)
        self._refresh_update_status()
        p = self.parent()
        if p is not None and hasattr(p, "_on_update_preferences_changed"):
            p._on_update_preferences_changed(auto_check, mute_prompts)

    def _on_dialog_ignored_version(self, ver: str) -> None:
        self._cfg.ignored_update_version = ver
        self._refresh_update_status()
        p = self.parent()
        if p is not None and hasattr(p, "_on_ignore_update_version"):
            p._on_ignore_update_version(ver)

    def _reset_ignored_version(self) -> None:
        self._cfg.ignored_update_version = ""
        self._refresh_update_status()
        p = self.parent()
        if p is not None and hasattr(p, "_cfg_mgr"):
            p._cfg_mgr.save()

    def _open_update_dialog(self, mode: str) -> None:
        from .update_dialog import UpdateDialog

        self._cfg.auto_check_updates = self.chk_auto_update.isChecked()
        self._cfg.mute_update_prompts = self.chk_mute_updates.isChecked()
        dlg = UpdateDialog(__version__, self._cfg, mode=mode, parent=self)
        dlg.preferences_changed.connect(self._sync_update_prefs_from_dialog)
        dlg.ignore_version_requested.connect(self._on_dialog_ignored_version)
        dlg.exec()

    def _check_update_now(self) -> None:
        self._open_update_dialog("checking")

    def _show_whats_new(self) -> None:
        self._open_update_dialog("whats_new")

    def _save(self) -> None:
        self._cfg.enable_frosted_glass = self.chk_frosted.isChecked()
        self._cfg.background_opacity = int(self.slider_opacity.value())
        self._cfg.opening_mode = self.cmb_opening.currentData() or OpeningMode.DIFFERENT_FOLDER
        self._cfg.window_strategy = self.cmb_strategy.currentData() or WindowStrategy.SMART_FIT
        self._cfg.double_click_action = self.cmb_dblclick.currentData() or DoubleClickAction.FULLSCREEN
        self._cfg.wheel_action = self.cmb_wheel.currentData() or "zoom"
        self._cfg.filmstrip_wheel_scroll = self.chk_filmstrip_wheel.isChecked()
        self._cfg.pan_button = self.cmb_pan.currentData() or "both"
        self._cfg.auto_hide_ui = bool(self.cmb_toolbar.currentData())
        self._cfg.auto_hide_video_controls = self.chk_auto_hide_video.isChecked()
        self._cfg.show_filmstrip = self.chk_show_filmstrip.isChecked()
        self._cfg.filmstrip_thumb_size = int(self.spin_filmstrip_size.value())
        self._cfg.canvas_bg_mode = self.cmb_bg.currentData() or "dark"
        self._cfg.custom_canvas_color = self._custom_bg_color
        self._cfg.show_checkerboard = self.chk_checker.isChecked()
        self._cfg.checker_tone = self.cmb_checker_tone.currentData() or "soft"
        self._cfg.checker_size = int(self.cmb_checker_size.currentData() or 12)
        self._cfg.global_hotkey_enabled = self.chk_global_hotkey.isChecked()
        self._cfg.smooth_zoom = self.chk_smooth_zoom.isChecked()
        self._cfg.auto_check_updates = self.chk_auto_update.isChecked()
        self._cfg.mute_update_prompts = self.chk_mute_updates.isChecked()
        self._cfg.sort_mode = self.cmb_sort.currentData() or SortMode.NAME
        self._cfg.sort_descending = self.chk_desc.isChecked()
        self._cfg.recursive_scan = self.chk_recursive.isChecked()
        self._cfg.loop_navigation = self.chk_loop.isChecked()
        self._cfg.slideshow_interval_sec = float(self.spin_slide.value())
        self._cfg.confirm_delete = self.chk_confirm_del.isChecked()
        self._cfg.enable_recent_files = self.chk_recent.isChecked()
        if not self._cfg.enable_recent_files:
            self._cfg.recent_files = []
        self.settings_applied.emit()
        self.accept()
