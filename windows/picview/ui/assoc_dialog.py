"""Dedicated File Association & Default Image Viewer manager dialog for WhiteSee."""

from __future__ import annotations

from PySide6.QtCore import QSize, Qt, Signal
from PySide6.QtGui import QColor, QPainter
from PySide6.QtWidgets import (
    QCheckBox,
    QDialog,
    QFrame,
    QGridLayout,
    QHBoxLayout,
    QLabel,
    QPushButton,
    QScrollArea,
    QVBoxLayout,
    QWidget,
)

from ..core.config import AppConfig
from ..core.folder_scanner import IMAGE_EXTENSIONS, SUPPORTED_EXTENSIONS
from ..core.win_integration import (
    FORMAT_GROUPS,
    apply_windows_dwm_style,
    get_default_viewer_status,
    open_windows_default_apps_settings,
    register_file_associations,
    unregister_context_menu_and_openwith,
)
from .theme import get_app_icon, get_icon


class FileAssociationDialog(QDialog):
    """PotPlayer / Honeyview-style image format association & Windows Default App manager."""

    associations_updated = Signal(str)

    def __init__(self, config: AppConfig, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._cfg = config
        self._ext_checks: dict[str, QCheckBox] = {}
        self._group_checks: dict[str, QCheckBox] = {}

        self.setWindowTitle("WhiteSee - 关联图片格式与设为系统默认")
        self.setWindowIcon(get_app_icon(64))
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setFixedSize(650, 645)
        self.setStyleSheet(
            """
            QDialog {
                background: transparent;
                color: #EAECEF;
            }
            QWidget#StatusBanner {
                background-color: rgba(10, 132, 255, 24);
                border: 1px solid rgba(56, 189, 248, 65);
                border-radius: 12px;
            }
            QWidget#GroupCard {
                background-color: rgba(255, 255, 255, 10);
                border: 1px solid rgba(255, 255, 255, 18);
                border-radius: 12px;
            }
            QCheckBox {
                font-size: 12px;
                color: #E2E8F0;
                spacing: 6px;
                background: transparent;
            }
            QCheckBox::indicator {
                width: 15px; height: 15px; border-radius: 4px;
                border: 1px solid rgba(255, 255, 255, 72);
                background: rgba(255, 255, 255, 12);
            }
            QCheckBox::indicator:checked {
                background: #0A84FF;
                border: 1px solid #0A84FF;
            }
            """
        )

        root = QVBoxLayout(self)
        root.setContentsMargins(18, 16, 18, 16)
        root.setSpacing(12)

        # Header with Apple-Photos-style WhiteSee icon
        hdr_row = QHBoxLayout()
        hdr_row.setSpacing(10)
        logo_btn = QPushButton()
        logo_btn.setIcon(get_app_icon(36))
        logo_btn.setIconSize(QSize(34, 34))
        logo_btn.setFixedSize(38, 38)
        logo_btn.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        logo_btn.setStyleSheet("background: transparent; border: none;")
        hdr_row.addWidget(logo_btn)

        hdr_txt = QVBoxLayout()
        hdr_txt.setSpacing(2)
        t_lbl = QLabel("图片格式关联与默认看图设置")
        t_lbl.setStyleSheet("font-size: 17px; font-weight: 600; color: #F8FAFC;")
        s_lbl = QLabel("勾选需要由 WhiteSee 打开的图片格式，并一键加入「打开方式」或设为系统默认应用")
        s_lbl.setStyleSheet("font-size: 12px; color: #94A3B8;")
        hdr_txt.addWidget(t_lbl)
        hdr_txt.addWidget(s_lbl)
        hdr_row.addLayout(hdr_txt, 1)
        root.addLayout(hdr_row)

        # Live status banner
        banner = QWidget()
        banner.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        banner.setObjectName("StatusBanner")
        b_lay = QVBoxLayout(banner)
        b_lay.setContentsMargins(14, 10, 14, 10)
        b_lay.setSpacing(4)

        self.lbl_status = QLabel()
        self.lbl_status.setWordWrap(True)
        self.lbl_status.setStyleSheet("font-size: 13px; font-weight: 500; color: #F1F5F9; background: transparent;")
        b_lay.addWidget(self.lbl_status)

        self.lbl_hint = QLabel(
            "关于为何未一键强改系统默认：Windows 10/11 对已占用扩展名（如 .jpg / .png / .mp4）的默认打开方式"
            "实施内核级 UserChoice 签名保护（Win11 24H2 UCPD），任何第三方软件（即便管理员权限）均无法绕过系统保护直接修改。\n"
            "使用方法：勾选下方格式后点击右下角「应用关联并打开系统默认页」，系统设置窗口弹出后点击顶部「设为默认值」按钮，"
            "即可一次将此处注册的所有格式全部设为 WhiteSee 默认打开！"
        )
        self.lbl_hint.setWordWrap(True)
        self.lbl_hint.setStyleSheet("font-size: 11px; color: #93C5FD; background: transparent;")
        b_lay.addWidget(self.lbl_hint)
        root.addWidget(banner)

        # Quick selection preset buttons
        preset_row = QHBoxLayout()
        preset_row.setSpacing(8)
        lbl_sel = QLabel("快速选择：")
        lbl_sel.setStyleSheet("font-size: 12px; color: #94A3B8;")
        preset_row.addWidget(lbl_sel)

        for text, mode in (
            (f"全选全部 ({len(SUPPORTED_EXTENSIONS)}种)", "all"),
            (f"全部图片 ({len(IMAGE_EXTENSIONS)}种)", "images"),
            ("仅常见图片", "common"),
            ("清空", "none"),
        ):
            btn = QPushButton(text)
            btn.setCursor(Qt.CursorShape.PointingHandCursor)
            btn.setStyleSheet(self._pill_btn_qss())
            btn.clicked.connect(lambda _c=False, m=mode: self._apply_preset(m))
            preset_row.addWidget(btn)

        preset_row.addStretch(1)
        self.lbl_checked_count = QLabel()
        self.lbl_checked_count.setStyleSheet("font-size: 12px; font-weight: 600; color: #60A5FA;")
        preset_row.addWidget(self.lbl_checked_count)
        root.addLayout(preset_row)

        # Scrollable format groups
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        scroll.setStyleSheet("background: transparent;")

        body = QWidget()
        body.setStyleSheet("background: transparent;")
        body_lay = QVBoxLayout(body)
        body_lay.setContentsMargins(0, 0, 6, 6)
        body_lay.setSpacing(10)

        saved_set = set(config.associated_extensions) if config.associated_extensions else set(SUPPORTED_EXTENSIONS)

        for grp_key, grp_title, ext_list in FORMAT_GROUPS:
            card = QWidget()
            card.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
            card.setObjectName("GroupCard")
            c_lay = QVBoxLayout(card)
            c_lay.setContentsMargins(14, 10, 14, 12)
            c_lay.setSpacing(8)

            grp_chk = QCheckBox(f"{grp_title} ({len(ext_list)} 种)")
            grp_chk.setStyleSheet("font-size: 13px; font-weight: 600; color: #60A5FA; background: transparent;")
            grp_chk.clicked.connect(lambda checked, gk=grp_key: self._on_group_clicked(gk, checked))
            self._group_checks[grp_key] = grp_chk
            c_lay.addWidget(grp_chk)

            grid = QGridLayout()
            grid.setHorizontalSpacing(12)
            grid.setVerticalSpacing(6)
            cols = 6
            for idx, ext in enumerate(ext_list):
                chk = QCheckBox(ext.upper().lstrip("."))
                chk.setToolTip(f"关联 *{ext} 图片文件")
                chk.setChecked(ext in saved_set)
                chk.toggled.connect(self._sync_group_headers)
                self._ext_checks[ext] = chk
                grid.addWidget(chk, idx // cols, idx % cols)

            c_lay.addLayout(grid)
            body_lay.addWidget(card)

        body_lay.addStretch(1)
        scroll.setWidget(body)
        root.addWidget(scroll, 1)

        # Bottom action buttons
        foot = QHBoxLayout()
        foot.setSpacing(8)

        self.btn_unreg = QPushButton("取消所有关联")
        self.btn_unreg.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_unreg.setStyleSheet(
            """
            QPushButton {
                background: rgba(255, 255, 255, 12); color: #CBD5E1;
                border: 1px solid rgba(255, 255, 255, 20); border-radius: 9px;
                padding: 8px 13px; font-size: 12px;
            }
            QPushButton:hover { background: rgba(239, 68, 68, 190); color: #FFFFFF; }
            """
        )
        self.btn_unreg.clicked.connect(self._do_unregister)
        foot.addWidget(self.btn_unreg)

        foot.addStretch(1)

        self.btn_openwith_only = QPushButton("仅添加到右键与打开方式")
        self.btn_openwith_only.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_openwith_only.setStyleSheet(
            """
            QPushButton {
                background: rgba(255, 255, 255, 18); color: #F1F5F9;
                border: 1px solid rgba(255, 255, 255, 26); border-radius: 9px;
                padding: 8px 15px; font-size: 13px;
            }
            QPushButton:hover { background: rgba(255, 255, 255, 30); }
            """
        )
        self.btn_openwith_only.clicked.connect(lambda: self._do_associate(open_default_ui=False))
        foot.addWidget(self.btn_openwith_only)

        self.btn_set_default = QPushButton(" 关联选中格式并设为系统默认")
        self.btn_set_default.setIcon(get_icon("external", "#FFFFFF", 15))
        self.btn_set_default.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_set_default.setStyleSheet(
            """
            QPushButton {
                background: #0A84FF; color: #FFFFFF; border: none; border-radius: 9px;
                padding: 8px 18px; font-size: 13px; font-weight: 600;
            }
            QPushButton:hover { background: #1E90FF; }
            QPushButton:pressed { background: #0070E0; }
            """
        )
        self.btn_set_default.clicked.connect(lambda: self._do_associate(open_default_ui=True))
        foot.addWidget(self.btn_set_default)

        root.addLayout(foot)

        self._sync_group_headers()
        self._refresh_status()

    def paintEvent(self, event) -> None:
        p = QPainter(self)
        p.setCompositionMode(QPainter.CompositionMode.CompositionMode_Source)
        p.fillRect(self.rect(), QColor(10, 11, 15, 206 if self._cfg.enable_frosted_glass else 255))

    def showEvent(self, event) -> None:
        super().showEvent(event)
        apply_windows_dwm_style(
            int(self.winId()),
            rounded=True,
            backdrop="acrylic" if self._cfg.enable_frosted_glass else "none",
        )
        self._refresh_status()

    @staticmethod
    def _pill_btn_qss() -> str:
        return """
        QPushButton {
            background: rgba(255, 255, 255, 14);
            border: 1px solid rgba(255, 255, 255, 22);
            border-radius: 7px;
            padding: 5px 12px;
            color: #E2E8F0;
            font-size: 11px;
        }
        QPushButton:hover { background: rgba(10, 132, 255, 150); color: #FFFFFF; }
        """

    def _selected_extensions(self) -> list[str]:
        return [ext for ext, chk in self._ext_checks.items() if chk.isChecked()]

    def _apply_preset(self, mode: str) -> None:
        common_set = set(FORMAT_GROUPS[0][2])
        for ext, chk in self._ext_checks.items():
            chk.blockSignals(True)
            if mode == "all":
                chk.setChecked(True)
            elif mode == "images":
                chk.setChecked(ext in IMAGE_EXTENSIONS)
            elif mode == "common":
                chk.setChecked(ext in common_set)
            else:
                chk.setChecked(False)
            chk.blockSignals(False)
        self._sync_group_headers()

    def _on_group_clicked(self, grp_key: str, checked: bool) -> None:
        for gk, _, ext_list in FORMAT_GROUPS:
            if gk == grp_key:
                for ext in ext_list:
                    chk = self._ext_checks.get(ext)
                    if chk:
                        chk.blockSignals(True)
                        chk.setChecked(checked)
                        chk.blockSignals(False)
                break
        self._sync_group_headers()

    def _sync_group_headers(self) -> None:
        for gk, _, ext_list in FORMAT_GROUPS:
            g_chk = self._group_checks[gk]
            checked_cnt = sum(1 for e in ext_list if self._ext_checks[e].isChecked())
            g_chk.blockSignals(True)
            g_chk.setChecked(checked_cnt == len(ext_list))
            g_chk.blockSignals(False)

        total_sel = len(self._selected_extensions())
        self.lbl_checked_count.setText(f"已选 {total_sel} / {len(self._ext_checks)} 种")

    def _refresh_status(self) -> None:
        all_exts = sorted(self._ext_checks.keys())
        reg_ok, def_exts, other_exts = get_default_viewer_status(all_exts)
        total = len(all_exts)
        if len(def_exts) >= max(4, total // 2):
            self.lbl_status.setText(
                f"✅ WhiteSee 已注册全部 {total} 种格式，其中 {len(def_exts)}/{total} 种当前已为系统默认打开"
            )
            self.lbl_status.setStyleSheet("font-size: 13px; font-weight: 600; color: #4ADE80; background: transparent;")
        elif reg_ok:
            def_part = f"（当前已有 {len(def_exts)}/{total} 种为系统默认）" if def_exts else f"（已注册 {total} 种到「打开方式」，系统默认待确认）"
            self.lbl_status.setText(
                f"ℹ️ WhiteSee 已在右键与「打开方式」就绪{def_part}，点击右下角蓝钮后再点系统页顶部「设为默认值」。"
            )
            self.lbl_status.setStyleSheet("font-size: 13px; font-weight: 500; color: #FDE047; background: transparent;")
        else:
            self.lbl_status.setText("⚠️ 当前电脑尚未完整注册 WhiteSee，请勾选格式后点击下方蓝色按钮。")
            self.lbl_status.setStyleSheet("font-size: 13px; font-weight: 500; color: #FCA5A5; background: transparent;")

    def _do_associate(self, open_default_ui: bool) -> None:
        exts = self._selected_extensions()
        if not exts:
            self.lbl_status.setText("❌ 请至少勾选一种需要关联的图片格式！")
            self.lbl_status.setStyleSheet("font-size: 13px; color: #F87171; background: transparent;")
            return

        ok, msg = register_file_associations(
            extensions=exts,
            set_default_progid=True,
            open_windows_default_ui=open_default_ui,
        )
        if ok:
            self._cfg.auto_register_openwith = True
            self._cfg.associated_extensions = exts
        self._refresh_status()
        self.lbl_status.setText(("✅ " if ok else "❌ ") + msg)
        self.lbl_status.setStyleSheet(
            f"font-size: 13px; font-weight: 500; color: {'#4ADE80' if ok else '#F87171'}; background: transparent;"
        )
        self.associations_updated.emit(msg)

    def _do_unregister(self) -> None:
        ok, msg = unregister_context_menu_and_openwith()
        if ok:
            self._cfg.auto_register_openwith = False
        self._refresh_status()
        self.lbl_status.setText(("✅ " if ok else "❌ ") + msg)
        self.associations_updated.emit(msg)
