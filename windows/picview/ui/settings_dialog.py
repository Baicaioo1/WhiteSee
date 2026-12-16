"""Dark frosted preferences dialog with window strategy, browsing, and Windows Explorer integration."""

from __future__ import annotations

from PySide6.QtCore import Qt, Signal
from PySide6.QtGui import QColor
from PySide6.QtWidgets import (
    QCheckBox,
    QColorDialog,
    QComboBox,
    QDialog,
    QDoubleSpinBox,
    QFrame,
    QHBoxLayout,
    QLabel,
    QPushButton,
    QScrollArea,
    QVBoxLayout,
    QWidget,
)

from .. import __version__
from ..core.config import AppConfig, DoubleClickAction, SortMode, WindowStrategy
from ..core.win_integration import (
    apply_windows_dwm_style,
    get_default_viewer_status,
    is_context_menu_registered,
    register_context_menu_and_openwith,
    register_file_associations,
    unregister_context_menu_and_openwith,
)


class SettingsDialog(QDialog):
    """Minimalist dark glass settings dialog."""

    settings_applied = Signal()

    def __init__(self, config: AppConfig, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._cfg = config
        self.setWindowTitle("WhiteSee 偏好设置")
        self.setFixedSize(588, 630)
        self.setStyleSheet(
            """
            QDialog {
                background-color: #16181F;
                color: #EAECEF;
            }
            QLabel#SectionTitle {
                font-size: 12px;
                font-weight: 600;
                color: #60A5FA;
                margin-top: 6px;
            }
            QWidget#Card {
                background-color: rgba(255, 255, 255, 10);
                border: 1px solid rgba(255, 255, 255, 18);
                border-radius: 12px;
            }
            QCheckBox {
                font-size: 13px;
                color: #E2E8F0;
                spacing: 8px;
                background: transparent;
            }
            QCheckBox::indicator {
                width: 16px; height: 16px; border-radius: 4px;
                border: 1px solid rgba(255, 255, 255, 70);
                background: rgba(255, 255, 255, 12);
            }
            QCheckBox::indicator:checked {
                background: #0A84FF;
                border: 1px solid #0A84FF;
            }
            QDoubleSpinBox {
                background: rgba(255, 255, 255, 16);
                border: 1px solid rgba(255, 255, 255, 24);
                border-radius: 7px;
                padding: 4px 8px;
                color: #F8FAFC;
                font-size: 13px;
            }
            """
        )

        root = QVBoxLayout(self)
        root.setContentsMargins(18, 16, 18, 16)
        root.setSpacing(12)

        hdr = QLabel("偏好设置")
        hdr.setStyleSheet("font-size: 18px; font-weight: 600; color: #F8FAFC;")
        root.addWidget(hdr)

        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        scroll.setStyleSheet("background: transparent;")

        body = QWidget()
        body.setStyleSheet("background: transparent;")
        b_lay = QVBoxLayout(body)
        b_lay.setContentsMargins(0, 0, 6, 8)
        b_lay.setSpacing(12)

        # --- Card 1: Viewing & Window Strategy ---
        b_lay.addWidget(self._section("看图与窗口策略"))
        c1, c1_lay = self._card()

        self.cmb_strategy = QComboBox()
        self._strategy_keys = list(WindowStrategy.LABELS.keys())
        for k in self._strategy_keys:
            self.cmb_strategy.addItem(WindowStrategy.LABELS[k], k)
        if config.window_strategy in self._strategy_keys:
            self.cmb_strategy.setCurrentIndex(self._strategy_keys.index(config.window_strategy))
        c1_lay.addLayout(self._row("打开图片窗口适应策略", self.cmb_strategy))

        self.cmb_dblclick = QComboBox()
        self._dbl_keys = list(DoubleClickAction.LABELS.keys())
        for k in self._dbl_keys:
            self.cmb_dblclick.addItem(DoubleClickAction.LABELS[k], k)
        if config.double_click_action in self._dbl_keys:
            self.cmb_dblclick.setCurrentIndex(self._dbl_keys.index(config.double_click_action))
        c1_lay.addLayout(self._row("双击图片默认行为", self.cmb_dblclick))

        self.cmb_wheel = QComboBox()
        self.cmb_wheel.addItem("缩放图片（Shift + 滚轮切换）", "zoom")
        self.cmb_wheel.addItem("切换上下张（Ctrl + 滚轮缩放）", "navigate")
        self.cmb_wheel.setCurrentIndex(0 if config.wheel_action == "zoom" else 1)
        c1_lay.addLayout(self._row("鼠标滚轮默认行为", self.cmb_wheel))

        self.cmb_pan = QComboBox()
        for lbl, val in (
            ("左键或中键（推荐，按住滚轮随时平移）", "both"),
            ("仅左键拖拽平移", "left"),
            ("仅中键（按住鼠标滚轮拖拽平移）", "middle"),
        ):
            self.cmb_pan.addItem(lbl, val)
        pan_idx = {"both": 0, "left": 1, "middle": 2}.get(config.pan_button, 0)
        self.cmb_pan.setCurrentIndex(pan_idx)
        c1_lay.addLayout(self._row("放大后拖动大图按键", self.cmb_pan))

        self.cmb_toolbar = QComboBox()
        self.cmb_toolbar.addItem("自动隐藏（鼠标移动时显示，按 Tab 临时固定）", True)
        self.cmb_toolbar.addItem("始终显示（一直在）", False)
        self.cmb_toolbar.setCurrentIndex(0 if config.auto_hide_ui else 1)
        c1_lay.addLayout(self._row("底部工具栏显示模式", self.cmb_toolbar))

        # Canvas background color row
        self._custom_bg_color = config.custom_canvas_color or "#202124"
        bg_box = QWidget()
        bg_box.setStyleSheet("background: transparent;")
        bg_lay = QHBoxLayout(bg_box)
        bg_lay.setContentsMargins(0, 0, 0, 0)
        bg_lay.setSpacing(6)
        self.cmb_bg = QComboBox()
        for lbl, val in (
            ("深灰 (#111216)", "dark"),
            ("浅灰 (#EAECEF)", "light"),
            ("自定义纯色", "custom"),
        ):
            self.cmb_bg.addItem(lbl, val)
        self.cmb_bg.setCurrentIndex({"dark": 0, "light": 1, "custom": 2}.get(config.canvas_bg_mode, 0))
        self.btn_bg_color = QPushButton("选色…")
        self.btn_bg_color.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_bg_color.setFixedWidth(68)
        self._refresh_bg_swatch()
        self.btn_bg_color.clicked.connect(self._pick_custom_bg_color)
        bg_lay.addWidget(self.cmb_bg)
        bg_lay.addWidget(self.btn_bg_color)
        c1_lay.addLayout(self._row("画布背景底色", bg_box))

        self.chk_checker = QCheckBox("透明图片（PNG / WebP / SVG）背后显示棋盘格")
        self.chk_checker.setChecked(config.show_checkerboard)
        c1_lay.addWidget(self.chk_checker)

        chk_box = QWidget()
        chk_box.setStyleSheet("background: transparent;")
        chk_lay = QHBoxLayout(chk_box)
        chk_lay.setContentsMargins(0, 0, 0, 0)
        chk_lay.setSpacing(6)
        self.cmb_checker_tone = QComboBox()
        for lbl, val in (
            ("柔和浅灰", "soft"),
            ("柔和深灰", "graphite"),
            ("经典对比", "classic"),
        ):
            self.cmb_checker_tone.addItem(lbl, val)
        self.cmb_checker_tone.setCurrentIndex(
            {"soft": 0, "graphite": 1, "classic": 2}.get(config.checker_tone, 0)
        )
        self.cmb_checker_size = QComboBox()
        for lbl, val in (("小 (8 px)", 8), ("中 (12 px)", 12), ("大 (18 px)", 18)):
            self.cmb_checker_size.addItem(lbl, val)
        self.cmb_checker_size.setCurrentIndex({8: 0, 12: 1, 18: 2}.get(config.checker_size, 1))
        chk_lay.addWidget(self.cmb_checker_tone)
        chk_lay.addWidget(self.cmb_checker_size)
        c1_lay.addLayout(self._row("透明棋盘格配色与格子大小", chk_box))

        self.chk_global_hotkey = QCheckBox(
            "开启全局快捷键 (Ctrl+Alt+N)：任意界面一键将剪贴板钉为桌面贴图或便签"
        )
        self.chk_global_hotkey.setChecked(config.global_hotkey_enabled)
        c1_lay.addWidget(self.chk_global_hotkey)

        self.chk_smooth_zoom = QCheckBox("开启滚轮丝滑缩放动画（关闭则为逐档瞬时缩放）")
        self.chk_smooth_zoom.setChecked(config.smooth_zoom)
        c1_lay.addWidget(self.chk_smooth_zoom)

        b_lay.addWidget(c1)

        # --- Card 2: Browsing & Folder ---
        b_lay.addWidget(self._section("文件夹浏览与排序"))
        c2, c2_lay = self._card()

        self.cmb_sort = QComboBox()
        self._sort_keys = list(SortMode.LABELS.keys())
        for k in self._sort_keys:
            self.cmb_sort.addItem(SortMode.LABELS[k], k)
        if config.sort_mode in self._sort_keys:
            self.cmb_sort.setCurrentIndex(self._sort_keys.index(config.sort_mode))
        c2_lay.addLayout(self._row("默认排序方式", self.cmb_sort))

        self.chk_desc = QCheckBox("降序排列")
        self.chk_desc.setChecked(config.sort_descending)
        c2_lay.addWidget(self.chk_desc)

        self.chk_recursive = QCheckBox("递归浏览子文件夹内的图片")
        self.chk_recursive.setChecked(config.recursive_scan)
        c2_lay.addWidget(self.chk_recursive)

        self.chk_loop = QCheckBox("翻至末尾时循环回到第一张")
        self.chk_loop.setChecked(config.loop_navigation)
        c2_lay.addWidget(self.chk_loop)

        self.spin_slide = QDoubleSpinBox()
        self.spin_slide.setRange(0.5, 60.0)
        self.spin_slide.setSingleStep(0.5)
        self.spin_slide.setSuffix(" 秒")
        self.spin_slide.setValue(config.slideshow_interval_sec)
        c2_lay.addLayout(self._row("幻灯片自动切换间隔", self.spin_slide))

        self.chk_confirm_del = QCheckBox("移至回收站前弹出确认提示")
        self.chk_confirm_del.setChecked(config.confirm_delete)
        c2_lay.addWidget(self.chk_confirm_del)

        recent_row = QHBoxLayout()
        recent_row.setSpacing(8)
        self.chk_recent = QCheckBox("开启「最近打开」记录（关闭时不读取与记录历史）")
        self.chk_recent.setChecked(config.enable_recent_files)
        recent_row.addWidget(self.chk_recent)
        recent_row.addStretch(1)

        self.btn_clear_recent = QPushButton("清空记录")
        self.btn_clear_recent.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_clear_recent.setStyleSheet(
            """
            QPushButton {
                background: rgba(255, 255, 255, 14); color: #CBD5E1;
                border: 1px solid rgba(255, 255, 255, 22); border-radius: 7px;
                padding: 4px 10px; font-size: 12px;
            }
            QPushButton:hover { background: rgba(239, 68, 68, 175); color: #FFFFFF; }
            """
        )
        self.btn_clear_recent.clicked.connect(self._clear_recent_now)
        recent_row.addWidget(self.btn_clear_recent)
        c2_lay.addLayout(recent_row)
        b_lay.addWidget(c2)

        # --- Card 2.5: Software Update & Changelog ---
        b_lay.addWidget(self._section("软件更新与版本说明"))
        c_upd, c_upd_lay = self._card()

        self.lbl_update_status = QLabel()
        self.lbl_update_status.setWordWrap(True)
        self.lbl_update_status.setStyleSheet("font-size: 12px; color: #94A3B8; background: transparent;")
        c_upd_lay.addWidget(self.lbl_update_status)

        self.chk_auto_update = QCheckBox("自动检查更新（启动时后台检测 GitHub 新版本）")
        self.chk_auto_update.setChecked(config.auto_check_updates)
        self.chk_auto_update.toggled.connect(lambda _v: self._refresh_update_status())
        c_upd_lay.addWidget(self.chk_auto_update)

        self.chk_mute_updates = QCheckBox("不提示更新（关闭自动更新弹窗提醒，仍可手动检查）")
        self.chk_mute_updates.setChecked(config.mute_update_prompts)
        self.chk_mute_updates.toggled.connect(lambda _v: self._refresh_update_status())
        c_upd_lay.addWidget(self.chk_mute_updates)

        upd_btn_row = QHBoxLayout()
        upd_btn_row.setSpacing(8)
        self.btn_check_update = QPushButton("检查更新…")
        self.btn_check_update.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_check_update.setStyleSheet(
            "QPushButton { background: #0A84FF; color: #FFF; border: none; border-radius: 7px; "
            "padding: 6px 12px; font-size: 12px; font-weight: 600; } "
            "QPushButton:hover { background: #1E90FF; }"
        )
        self.btn_check_update.clicked.connect(self._check_update_now)

        self.btn_whats_new = QPushButton("查看本次更新内容")
        self.btn_whats_new.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_whats_new.setStyleSheet(
            "QPushButton { background: rgba(255,255,255,14); color: #E2E8F0; border: 1px solid rgba(255,255,255,22); "
            "border-radius: 7px; padding: 6px 10px; font-size: 12px; } "
            "QPushButton:hover { background: rgba(255,255,255,26); }"
        )
        self.btn_whats_new.clicked.connect(self._show_whats_new)

        self.btn_reset_ignored = QPushButton("恢复已忽略版本")
        self.btn_reset_ignored.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_reset_ignored.setStyleSheet(self.btn_whats_new.styleSheet())
        self.btn_reset_ignored.clicked.connect(self._reset_ignored_version)

        upd_btn_row.addWidget(self.btn_check_update)
        upd_btn_row.addWidget(self.btn_whats_new)
        upd_btn_row.addWidget(self.btn_reset_ignored)
        upd_btn_row.addStretch(1)
        c_upd_lay.addLayout(upd_btn_row)
        b_lay.addWidget(c_upd)
        self._refresh_update_status()

        # --- Card 3: Windows Explorer Integration & Default App ---
        b_lay.addWidget(self._section("格式关联与默认看图软件（无需管理员权限）"))
        c3, c3_lay = self._card()

        self.lbl_reg_status = QLabel()
        self.lbl_reg_status.setWordWrap(True)
        self.lbl_reg_status.setStyleSheet("font-size: 12px; color: #94A3B8; background: transparent;")
        c3_lay.addWidget(self.lbl_reg_status)

        reg_row = QHBoxLayout()
        reg_row.setSpacing(8)
        self.btn_assoc_mgr = QPushButton("选择格式并设为系统默认…")
        self.btn_assoc_mgr.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_assoc_mgr.setStyleSheet(
            """
            QPushButton {
                background: #0A84FF; color: #FFF; border: none; border-radius: 8px;
                padding: 7px 14px; font-size: 12px; font-weight: 600;
            }
            QPushButton:hover { background: #1E90FF; }
            """
        )
        self.btn_assoc_mgr.clicked.connect(self._open_assoc_dialog)

        self.btn_reg = QPushButton("一键加入打开方式")
        self.btn_reg.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_reg.setStyleSheet(
            """
            QPushButton {
                background: rgba(255, 255, 255, 16); color: #E2E8F0;
                border: 1px solid rgba(255,255,255,22); border-radius: 8px;
                padding: 7px 12px; font-size: 12px;
            }
            QPushButton:hover { background: rgba(255, 255, 255, 28); }
            """
        )
        self.btn_reg.clicked.connect(self._do_register)

        self.btn_unreg = QPushButton("取消关联")
        self.btn_unreg.setCursor(Qt.CursorShape.PointingHandCursor)
        self.btn_unreg.setStyleSheet(
            """
            QPushButton {
                background: rgba(255, 255, 255, 14); color: #CBD5E1;
                border: 1px solid rgba(255,255,255,20); border-radius: 8px;
                padding: 7px 11px; font-size: 12px;
            }
            QPushButton:hover { background: rgba(239, 68, 68, 175); color: #FFF; }
            """
        )
        self.btn_unreg.clicked.connect(self._do_unregister)

        reg_row.addWidget(self.btn_assoc_mgr)
        reg_row.addWidget(self.btn_reg)
        reg_row.addWidget(self.btn_unreg)
        reg_row.addStretch(1)
        c3_lay.addLayout(reg_row)

        tip = QLabel("提示：软件首次在任意电脑运行会自动把当前路径加入「打开方式」；点击「选择格式并设为系统默认」可勾选具体格式并直达系统默认确认。")
        tip.setWordWrap(True)
        tip.setStyleSheet("font-size: 11px; color: rgba(148, 163, 184, 190); background: transparent;")
        c3_lay.addWidget(tip)
        b_lay.addWidget(c3)

        # --- Card 4: Shortcuts Reference ---
        b_lay.addWidget(self._section("常用快捷键速查"))
        c4, c4_lay = self._card()
        shortcuts = [
            ("← / →  或  A / D", "上一张 / 下一张图片"),
            ("滚轮  或  按住中键拖动", "平滑缩放 / 任意模式按住滚轮拖拽平移大图"),
            ("1  /  0", "实际大小 100% / 适应窗口"),
            ("C  /  Enter  /  Esc", "进入裁剪与去透明边 / 应用裁剪 / 取消裁剪"),
            ("L / R / H / V / Ctrl+Z", "旋转 90° / 水平垂直镜像 / 多步撤销编辑"),
            ("Ctrl+S / Ctrl+Shift+S", "导出当前图片副本 / 批量格式转换与缩放"),
            ("P / Ctrl+Alt+N", "当前图钉到桌面 / 全局一键剪贴板贴图或便签"),
            ("O", "离线 Windows OCR 文字提取"),
            ("I / T / G / Tab", "EXIF 直方图 / 胶片条 / 网格画廊 / 临时固定工具栏"),
            ("F / F11 / Space", "沉浸式全屏 / 动图暂停播放（静态图切下一张）"),
            ("Ctrl+C / Ctrl+V", "复制图片 / 粘贴剪贴板图片"),
            ("Delete  /  Esc", "移至回收站 / 退出全屏或关闭窗口"),
        ]
        for key, desc in shortcuts:
            r = QHBoxLayout()
            lk = QLabel(key)
            lk.setFixedWidth(148)
            lk.setStyleSheet("font-size: 12px; font-weight: 600; color: #93C5FD; background: transparent;")
            ld = QLabel(desc)
            ld.setStyleSheet("font-size: 12px; color: #CBD5E1; background: transparent;")
            r.addWidget(lk)
            r.addWidget(ld, 1)
            c4_lay.addLayout(r)
        b_lay.addWidget(c4)
        b_lay.addStretch(1)

        scroll.setWidget(body)
        root.addWidget(scroll, 1)

        # Bottom action buttons
        foot = QHBoxLayout()
        foot.addStretch(1)
        btn_cancel = QPushButton("取消")
        btn_cancel.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_cancel.setStyleSheet(
            """
            QPushButton {
                background: rgba(255,255,255,14); border: 1px solid rgba(255,255,255,22);
                border-radius: 8px; padding: 7px 18px; font-size: 13px; color: #E2E8F0;
            }
            QPushButton:hover { background: rgba(255,255,255,26); }
            """
        )
        btn_cancel.clicked.connect(self.reject)

        btn_save = QPushButton("保存并应用")
        btn_save.setCursor(Qt.CursorShape.PointingHandCursor)
        btn_save.setStyleSheet(
            """
            QPushButton {
                background: #0A84FF; border: none; border-radius: 8px;
                padding: 7px 20px; font-size: 13px; font-weight: 500; color: #FFFFFF;
            }
            QPushButton:hover { background: #1E90FF; }
            """
        )
        btn_save.clicked.connect(self._save)

        foot.addWidget(btn_cancel)
        foot.addWidget(btn_save)
        root.addLayout(foot)

        self._refresh_reg_status()

    def showEvent(self, event) -> None:
        super().showEvent(event)
        apply_windows_dwm_style(int(self.winId()), rounded=True)

    def _section(self, title: str) -> QLabel:
        lbl = QLabel(title)
        lbl.setObjectName("SectionTitle")
        return lbl

    def _card(self) -> tuple[QWidget, QVBoxLayout]:
        w = QWidget()
        w.setAttribute(Qt.WidgetAttribute.WA_StyledBackground, True)
        w.setObjectName("Card")
        lay = QVBoxLayout(w)
        lay.setContentsMargins(14, 12, 14, 12)
        lay.setSpacing(10)
        return w, lay

    def _row(self, label: str, widget: QWidget) -> QHBoxLayout:
        r = QHBoxLayout()
        lbl = QLabel(label)
        lbl.setStyleSheet("font-size: 13px; color: #E2E8F0; background: transparent;")
        r.addWidget(lbl)
        r.addStretch(1)
        r.addWidget(widget)
        return r

    def _refresh_reg_status(self) -> None:
        reg_ok, def_exts, _ = get_default_viewer_status()
        if def_exts and len(def_exts) >= 4:
            self.lbl_reg_status.setText(f"当前状态：✅ 已关联并设为默认看图软件（{', '.join(def_exts)} 等）")
            self.lbl_reg_status.setStyleSheet("font-size: 12px; color: #4ADE80; background: transparent;")
        elif reg_ok or is_context_menu_registered():
            self.lbl_reg_status.setText("当前状态：✅ 已注册到右键菜单与「打开方式」（点击下方蓝钮可设为系统默认）")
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
        fg = "#111216" if lum > 150 else "#F8FAFC"
        self.btn_bg_color.setStyleSheet(
            f"QPushButton {{ background: {col.name()}; color: {fg}; border: 1px solid rgba(255,255,255,48); "
            f"border-radius: 7px; padding: 4px 8px; font-size: 12px; font-weight: 600; }}"
        )

    def _pick_custom_bg_color(self) -> None:
        chosen = QColorDialog.getColor(QColor(self._custom_bg_color), self, "选择画布背景颜色")
        if chosen.isValid():
            self._custom_bg_color = chosen.name()
            self._refresh_bg_swatch()
            self.cmb_bg.setCurrentIndex(2)  # switch to "custom"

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
        self._cfg.window_strategy = self.cmb_strategy.currentData() or WindowStrategy.SMART_FIT
        self._cfg.double_click_action = self.cmb_dblclick.currentData() or DoubleClickAction.FULLSCREEN
        self._cfg.wheel_action = self.cmb_wheel.currentData() or "zoom"
        self._cfg.pan_button = self.cmb_pan.currentData() or "both"
        self._cfg.auto_hide_ui = bool(self.cmb_toolbar.currentData())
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
