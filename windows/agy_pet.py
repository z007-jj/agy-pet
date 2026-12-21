#!/usr/bin/env python3
"""AgyPet for Windows — Native PySide6 desktop companion for Google Antigravity."""

import ctypes
import json
import math
import os
import random
import sys
import tempfile
import threading
import time
import urllib.request
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

from PySide6.QtCore import QPoint, QPointF, QRect, QRectF, QSize, Qt, QTimer, Signal, QObject
from PySide6.QtGui import (
    QAction,
    QActionGroup,
    QColor,
    QFont,
    QFontMetrics,
    QIcon,
    QImage,
    QPainter,
    QPainterPath,
    QPen,
    QPixmap,
)
from PySide6.QtWidgets import QApplication, QMenu, QSystemTrayIcon, QWidget

EVENTS_DIR = os.path.join(tempfile.gettempdir(), "agy-pet-events")
PID_FILE = os.path.join(EVENTS_DIR, ".pid")
BUBBLE_AUTH_FLAG = os.path.join(EVENTS_DIR, ".bubble_auth_enabled")
LS_ENV_FILE = os.path.join(EVENTS_DIR, ".ls_env.json")
SESSIONS_STORE = os.path.join(EVENTS_DIR, ".sessions.json")

PET_SCALES = [
    ("small", "小 (Small)", 0.36),
    ("medium", "中 (Medium)", 0.48),
    ("large", "大 (Large)", 0.62),
    ("xlarge", "特大 (XL)", 0.72),
]

SESSION_PALETTE = [
    QColor(82, 199, 250),
    QColor(173, 133, 250),
    QColor(71, 217, 158),
    QColor(250, 184, 71),
    QColor(250, 122, 173),
    QColor(115, 173, 255),
]

PET_STATES = {
    "idle": (0, 0.28),
    "walkRight": (1, 0.12),
    "walkLeft": (2, 0.12),
    "wave": (3, 0.16),
    "hop": (4, 0.13),
    "sleep": (5, 0.35),
    "thinking": (6, 0.24),
    "working": (7, 0.11),
    "alert": (8, 0.18),
}

PHASE_PRIORITY = {
    "approval": 6,
    "asking": 5,
    "error": 4,
    "working": 3,
    "thinking": 2,
    "done": 1,
    "custom": 0,
}

PET_CLICK_LINES = [
    "修行不可懈怠，代码亦然。",
    "多开几个对话也没关系，我帮你盯着！",
    "嗯？放心，我会守在这里。",
    "刀已归鞘，随时准备出击！",
    "专注当下，很快就能搞定。",
]


def play_sound(kind: str, enabled: bool) -> None:
    if not enabled or os.name != "nt":
        return
    try:
        import winsound

        if kind == "error":
            winsound.MessageBeep(winsound.MB_ICONHAND)
        elif kind == "done":
            winsound.MessageBeep(winsound.MB_ICONASTERISK)
        else:
            winsound.MessageBeep(winsound.MB_OK)
    except Exception:
        pass


def activate_antigravity_window() -> None:
    """Bring the Google Antigravity window to the foreground on Windows."""
    if os.name != "nt":
        return
    try:
        user32 = ctypes.windll.user32
        WNDENUMPROC = ctypes.WINFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)
        matched_hwnd = []

        def callback(hwnd, _lparam):
            if not user32.IsWindowVisible(hwnd):
                return True
            length = user32.GetWindowTextLengthW(hwnd)
            if length <= 0:
                return True
            buf = ctypes.create_unicode_buffer(length + 1)
            user32.GetWindowTextW(hwnd, buf, length + 1)
            title = buf.value.lower()
            if "antigravity" in title:
                matched_hwnd.append(hwnd)
                return False
            return True

        user32.EnumWindows(WNDENUMPROC(callback), 0)
        if matched_hwnd:
            hwnd = matched_hwnd[0]
            SW_RESTORE = 9
            if user32.IsIconic(hwnd):
                user32.ShowWindow(hwnd, SW_RESTORE)
            user32.SetForegroundWindow(hwnd)
    except Exception:
        pass


def color_for_conversation(conv_id: str) -> QColor:
    h = 5381
    for b in conv_id.encode("utf-8"):
        h = ((h << 5) + h + b) & 0xFFFFFFFFFFFFFFFF
    return SESSION_PALETTE[h % len(SESSION_PALETTE)]


def base_conv_id(key: str) -> str:
    raw = key.replace("auth::", "").replace("ask::", "")
    return raw.split("::")[0] if "::" in raw else raw


def write_approval_reply(request_id: str, decision: str) -> None:
    os.makedirs(EVENTS_DIR, exist_ok=True)
    tmp_path = os.path.join(EVENTS_DIR, f".reply-{request_id}.tmp")
    final_path = os.path.join(EVENTS_DIR, f"reply-{request_id}.json")
    try:
        with open(tmp_path, "w", encoding="utf-8") as f:
            json.dump({"decision": decision}, f)
        os.replace(tmp_path, final_path)
    except OSError:
        try:
            os.remove(tmp_path)
        except OSError:
            pass


def set_bubble_auth_flag(enabled: bool) -> None:
    os.makedirs(EVENTS_DIR, exist_ok=True)
    try:
        with open(BUBBLE_AUTH_FLAG, "w", encoding="utf-8") as f:
            f.write("1\n" if enabled else "0\n")
    except OSError:
        pass


class SpriteSheet:
    def __init__(self, directory: str):
        self.directory = directory
        meta_path = os.path.join(directory, "pet.json")
        with open(meta_path, "r", encoding="utf-8") as f:
            self.metadata = json.load(f)

        sheet_path = os.path.join(directory, self.metadata.get("spritesheetPath", "spritesheet.webp"))
        img = QImage(sheet_path)
        if img.isNull():
            raise RuntimeError(f"Failed to load spritesheet: {sheet_path}")
        img = img.convertToFormat(QImage.Format.Format_RGBA8888)

        cols, row_count = 8, 9
        self.frame_width = img.width() // cols
        self.frame_height = img.height() // row_count
        self.rows: List[List[QPixmap]] = []

        for r in range(row_count):
            row_frames: List[QPixmap] = []
            for c in range(cols):
                sub = img.copy(c * self.frame_width, r * self.frame_height, self.frame_width, self.frame_height)
                if self._has_content(sub):
                    row_frames.append(QPixmap.fromImage(sub))
            self.rows.append(row_frames)

    @staticmethod
    def _has_content(img: QImage) -> bool:
        w, h = img.width(), img.height()
        for y in range(0, h, 3):
            for x in range(0, w, 3):
                if img.pixelColor(x, y).alpha() > 16:
                    return True
        return False

    def frames(self, row: int) -> List[QPixmap]:
        if 0 <= row < len(self.rows) and self.rows[row]:
            return self.rows[row]
        return self.rows[0] if self.rows else []

    @staticmethod
    def discover_pets() -> List[Tuple[str, str, dict]]:
        base = os.path.expanduser("~/.codex/pets")
        if not os.path.isdir(base):
            return []
        results = []
        for entry in sorted(os.listdir(base)):
            full = os.path.join(base, entry)
            meta_path = os.path.join(full, "pet.json")
            if os.path.isdir(full) and os.path.isfile(meta_path):
                try:
                    with open(meta_path, "r", encoding="utf-8") as f:
                        meta = json.load(f)
                    results.append((entry, full, meta))
                except Exception:
                    pass
        return results


@dataclass
class ConversationSession:
    id: str
    phase: str
    body: str
    color: QColor
    conversation_title: Optional[str] = None
    workspace_name: Optional[str] = None
    topic: Optional[str] = None
    code_preview: Optional[str] = None
    options: List[str] = field(default_factory=list)
    approval_request_id: Optional[str] = None
    started_at: float = field(default_factory=time.time)
    updated_at: float = field(default_factory=time.time)
    expires_at: Optional[float] = None

    @property
    def base_id(self) -> str:
        return base_conv_id(self.id)

    @property
    def display_header(self) -> str:
        if self.id in ("custom-notice", "pet-chat"):
            return "Miyabi"
        if self.conversation_title:
            return self.conversation_title
        short_id = self.base_id[:4]
        if self.workspace_name:
            if self.topic:
                return f"{self.workspace_name} · {self.topic}"
            return f"{self.workspace_name} #{short_id}"
        if self.topic:
            return self.topic
        return f"对话 #{short_id}"


@dataclass
class BubbleCard:
    id: str
    icon: str
    header: str
    status_tag: str
    body: str
    accent_color: QColor
    code_preview: Optional[str] = None
    options: List[str] = field(default_factory=list)
    approval_request_id: Optional[str] = None
    footer_hint: Optional[str] = None
    is_urgent: bool = False
    is_clickable_to_open_app: bool = True


@dataclass
class CardHitBox:
    card_id: str
    card_rect: QRectF
    close_rect: QRectF
    approve_rect: Optional[QRectF]
    deny_rect: Optional[QRectF]
    approval_request_id: Optional[str]
    is_clickable_to_open_app: bool


class TitleSignals(QObject):
    resolved = Signal(str, str)


class AgyPetWindow(QWidget):
    def __init__(self):
        super().__init__()
        self.setWindowFlags(
            Qt.WindowType.FramelessWindowHint
            | Qt.WindowType.WindowStaysOnTopHint
            | Qt.WindowType.Tool
            | Qt.WindowType.WindowDoesNotAcceptFocus
        )
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, True)

        self.panel_width = 276
        self.max_panel_height = 480
        self.scale_key = "large"
        self.scale_factor = 0.62
        self.wander_enabled = True
        self.sound_enabled = True
        self.bubble_auth_enabled = True

        self.sheet: Optional[SpriteSheet] = None
        self.current_pet_folder = "miyabi-2"
        self.available_pets = SpriteSheet.discover_pets()
        self._load_pet(self.current_pet_folder)

        self.state = "idle"
        self.frame_index = 0
        self.last_frame_tick = 0.0
        self.last_card_refresh_tick = 0.0
        self.anim_override_until: Optional[float] = None
        self.last_activity_at = time.time()
        self.next_autonomous_switch_at = time.time() + 6.0

        self.sessions: Dict[str, ConversationSession] = {}
        self.title_cache: Dict[str, str] = {}
        self.title_last_fetched: Dict[str, float] = {}
        self.title_in_flight = set()
        self.cards: List[BubbleCard] = []
        self.hit_boxes: List[CardHitBox] = []

        self.dragging = False
        self.drag_start_global: Optional[QPoint] = None
        self.drag_start_pos: Optional[QPoint] = None
        self.did_drag = False

        self.title_signals = TitleSignals()
        self.title_signals.resolved.connect(self._on_title_resolved)

        self._write_pid()
        set_bubble_auth_flag(self.bubble_auth_enabled)
        self._load_persisted_sessions()
        self._drain_events(ignore_stale=True)

        # Position at bottom-right of primary screen
        screen = QApplication.primaryScreen().availableGeometry()
        init_h = self.required_height()
        self.resize(self.panel_width, init_h)
        self.move(screen.right() - self.panel_width - 18, screen.bottom() - init_h - 14)

        self._setup_tray()

        if not self.sessions:
            self._set_transient_anim("wave", 2.0)
            name = self.sheet.metadata.get("displayName", "Miyabi") if self.sheet else "Miyabi"
            self._show_pet_chat(f"{name} 已就位，已挂载 Antigravity 通知！", 4.0)
        else:
            self._refresh_cards()
            self._sync_anim_to_sessions()

        # Main 30fps loop
        self.tick_timer = QTimer(self)
        self.tick_timer.timeout.connect(self._tick)
        self.tick_timer.start(33)

        # Fast event queue poll (150ms)
        self.event_timer = QTimer(self)
        self.event_timer.timeout.connect(lambda: self._drain_events(ignore_stale=False))
        self.event_timer.start(150)

    def _write_pid(self) -> None:
        os.makedirs(EVENTS_DIR, exist_ok=True)
        with open(PID_FILE, "w", encoding="utf-8") as f:
            f.write(f"{os.getpid()}\n")

    def _load_pet(self, folder_name: str) -> None:
        target = os.path.join(os.path.expanduser("~/.codex/pets"), folder_name)
        if os.path.isdir(target):
            try:
                self.sheet = SpriteSheet(target)
                self.current_pet_folder = folder_name
                return
            except Exception:
                pass
        for folder, path, _ in self.available_pets:
            try:
                self.sheet = SpriteSheet(path)
                self.current_pet_folder = folder
                return
            except Exception:
                continue

    @property
    def sprite_size(self) -> QSize:
        if self.sheet:
            return QSize(
                int(self.sheet.frame_width * self.scale_factor),
                int(self.sheet.frame_height * self.scale_factor),
            )
        return QSize(118, 128)

    def _sprite_rect(self) -> QRectF:
        sz = self.sprite_size
        x = (self.width() - sz.width()) / 2.0
        y = self.height() - sz.height() - 5.0
        return QRectF(x, y, sz.width(), sz.height())

    def _make_tray_icon(self) -> QIcon:
        pm = QPixmap(32, 32)
        pm.fill(Qt.GlobalColor.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        pen = QPen(QColor(255, 255, 255), 2.4, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap, Qt.PenJoinStyle.RoundJoin)
        p.setPen(pen)
        path = QPainterPath()
        path.moveTo(5.0, 14.0)
        path.lineTo(7.0, 4.0)
        path.lineTo(13.0, 10.0)
        path.lineTo(19.0, 10.0)
        path.lineTo(25.0, 4.0)
        path.lineTo(27.0, 14.0)
        path.lineTo(25.5, 21.0)
        path.lineTo(16.0, 28.0)
        path.lineTo(6.5, 21.0)
        path.closeSubpath()
        p.drawPath(path)
        p.setBrush(QColor(255, 255, 255))
        p.setPen(Qt.PenStyle.NoPen)
        p.drawEllipse(QRectF(10.5, 15.5, 3.0, 3.0))
        p.drawEllipse(QRectF(18.5, 15.5, 3.0, 3.0))
        p.end()
        return QIcon(pm)

    def _setup_tray(self) -> None:
        self.tray = QSystemTrayIcon(self._make_tray_icon(), self)
        self.tray.setToolTip("AgyPet — Antigravity 智能伙伴")
        self.tray.setContextMenu(self._build_menu())
        self.tray.show()

    def _rebuild_tray_menu(self) -> None:
        self.tray.setContextMenu(self._build_menu())

    def _build_menu(self) -> QMenu:
        menu = QMenu()
        pet_name = self.sheet.metadata.get("displayName", "Miyabi") if self.sheet else "Miyabi"
        hdr = menu.addAction(f"AgyPet · {pet_name}")
        hdr.setEnabled(False)
        menu.addSeparator()

        vis_act = menu.addAction("隐藏伙伴" if self.isVisible() else "显示伙伴")
        vis_act.triggered.connect(self._toggle_visibility)

        clear_act = menu.addAction("清空所有气泡")
        clear_act.triggered.connect(self._clear_all_bubbles)

        reset_act = menu.addAction("唤回右下角")
        reset_act.triggered.connect(self._reset_position)

        menu.addSeparator()

        auth_act = menu.addAction("气泡内单次授权 (同意/拒绝)")
        auth_act.setCheckable(True)
        auth_act.setChecked(self.bubble_auth_enabled)
        auth_act.triggered.connect(self._toggle_bubble_auth)

        wander_act = menu.addAction("自由走动")
        wander_act.setCheckable(True)
        wander_act.setChecked(self.wander_enabled)
        wander_act.triggered.connect(self._toggle_wander)

        sound_act = menu.addAction("完成与询问提示音")
        sound_act.setCheckable(True)
        sound_act.setChecked(self.sound_enabled)
        sound_act.triggered.connect(self._toggle_sound)

        scale_menu = menu.addMenu("大小设置")
        scale_group = QActionGroup(scale_menu)
        for key, label, factor in PET_SCALES:
            act = scale_menu.addAction(label)
            act.setCheckable(True)
            act.setChecked(key == self.scale_key)
            act.triggered.connect(lambda _checked=False, k=key, f=factor: self._select_scale(k, f))
            scale_group.addAction(act)

        self.available_pets = SpriteSheet.discover_pets()
        if self.available_pets:
            pet_menu = menu.addMenu("切换模型 (~/.codex/pets)")
            for folder, _path, meta in self.available_pets:
                act = pet_menu.addAction(f"{meta.get('displayName', folder)} ({folder})")
                act.setCheckable(True)
                act.setChecked(folder == self.current_pet_folder)
                act.triggered.connect(lambda _checked=False, fl=folder: self._select_pet(fl))

        menu.addSeparator()

        test_act = menu.addAction("测试气泡内授权卡片")
        test_act.triggered.connect(self._send_test_card)

        quit_act = menu.addAction("退出 AgyPet")
        quit_act.triggered.connect(self._quit_app)
        return menu

    def _toggle_visibility(self) -> None:
        if self.isVisible():
            self.hide()
        else:
            self.show()
        self._rebuild_tray_menu()

    def _clear_all_bubbles(self) -> None:
        for s in self.sessions.values():
            if s.approval_request_id:
                write_approval_reply(s.approval_request_id, "force_ask")
        self.sessions.clear()
        self._refresh_cards()
        self._save_persisted_sessions()
        self._sync_anim_to_sessions()

    def _reset_position(self) -> None:
        screen = QApplication.primaryScreen().availableGeometry()
        self.move(screen.right() - self.width() - 18, screen.bottom() - self.height() - 14)
        self.show()
        self._set_transient_anim("wave", 1.8)
        self._rebuild_tray_menu()

    def _toggle_bubble_auth(self) -> None:
        self.bubble_auth_enabled = not self.bubble_auth_enabled
        set_bubble_auth_flag(self.bubble_auth_enabled)
        self._rebuild_tray_menu()

    def _toggle_wander(self) -> None:
        self.wander_enabled = not self.wander_enabled
        if not self.wander_enabled and self.state in ("walkLeft", "walkRight"):
            self._transition("idle")
        self._rebuild_tray_menu()

    def _toggle_sound(self) -> None:
        self.sound_enabled = not self.sound_enabled
        self._rebuild_tray_menu()

    def _select_scale(self, key: str, factor: float) -> None:
        self.scale_key = key
        self.scale_factor = factor
        self._sync_panel_height()
        self.update()
        self._rebuild_tray_menu()

    def _select_pet(self, folder: str) -> None:
        self._load_pet(folder)
        self._sync_panel_height()
        self._set_transient_anim("wave", 2.0)
        name = self.sheet.metadata.get("displayName", folder) if self.sheet else folder
        self._show_pet_chat(f"已切换到 {name}！", 3.0)
        self._rebuild_tray_menu()

    def _send_test_card(self) -> None:
        self._handle_hook_event({
            "event": "PreToolUse",
            "requestId": "demo-req-1",
            "toolCallId": "demo-tool-1",
            "conversationId": "demo-auth-1",
            "workspaceName": "agy-pet",
            "tool": "run_command",
            "detail": "请求执行沙箱外命令",
            "commandLine": "git status && dir",
            "lastUserInput": "测试单次授权",
            "needsApproval": True,
            "timestamp": time.time(),
        })

    def _quit_app(self) -> None:
        for s in self.sessions.values():
            if s.approval_request_id:
                write_approval_reply(s.approval_request_id, "force_ask")
                s.approval_request_id = None
                s.expires_at = None
        self._save_persisted_sessions()
        try:
            os.remove(PID_FILE)
        except OSError:
            pass
        self.tray.hide()
        QApplication.quit()

    def _save_persisted_sessions(self) -> None:
        now = time.time()
        items = []
        for s in self.sessions.values():
            if s.id in ("pet-chat", "custom-notice") or s.id.startswith("demo-") or s.base_id == "default" or s.phase == "custom":
                continue
            if s.expires_at is not None and now >= s.expires_at:
                continue
            items.append({
                "id": s.id,
                "conversationTitle": s.conversation_title,
                "workspaceName": s.workspace_name,
                "topic": s.topic,
                "phase": s.phase,
                "body": s.body,
                "codePreview": s.code_preview,
                "options": s.options,
                "startedAt": s.started_at,
                "updatedAt": s.updated_at,
                "expiresAt": s.expires_at,
            })
        os.makedirs(EVENTS_DIR, exist_ok=True)
        tmp = SESSIONS_STORE + ".tmp"
        try:
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(items, f, ensure_ascii=False)
            os.replace(tmp, SESSIONS_STORE)
        except OSError:
            pass

    def _load_persisted_sessions(self) -> None:
        if not os.path.exists(SESSIONS_STORE):
            return
        try:
            with open(SESSIONS_STORE, "r", encoding="utf-8") as f:
                items = json.load(f)
        except Exception:
            return
        now = time.time()
        for item in items:
            if now - item.get("updatedAt", 0) > 1800:
                continue
            exp = item.get("expiresAt")
            if exp is not None and now >= exp:
                continue
            sid = item["id"]
            bid = base_conv_id(sid)
            title = item.get("conversationTitle")
            if title:
                self.title_cache[bid] = title
            self.sessions[sid] = ConversationSession(
                id=sid,
                conversation_title=title,
                workspace_name=item.get("workspaceName"),
                topic=item.get("topic"),
                phase=item.get("phase", "thinking"),
                body=item.get("body", ""),
                code_preview=item.get("codePreview"),
                options=item.get("options", []),
                approval_request_id=None,
                started_at=item.get("startedAt", now),
                updated_at=item.get("updatedAt", now),
                expires_at=exp,
                color=color_for_conversation(bid),
            )

    def _drain_events(self, ignore_stale: bool) -> None:
        if not os.path.isdir(EVENTS_DIR):
            return
        now = time.time()
        try:
            files = sorted(
                fn for fn in os.listdir(EVENTS_DIR)
                if fn.endswith(".json") and not fn.startswith("reply-") and not fn.startswith(".")
            )
        except OSError:
            return
        for fn in files:
            full = os.path.join(EVENTS_DIR, fn)
            try:
                with open(full, "r", encoding="utf-8") as f:
                    ev = json.load(f)
                os.remove(full)
            except Exception:
                continue
            if ignore_stale and ev.get("timestamp") and (now - ev["timestamp"]) > 10.0:
                continue
            self._handle_hook_event(ev)

    def _fetch_title_if_needed(self, conv_id: str, force: bool = False) -> None:
        if conv_id in self.title_in_flight:
            return
        now = time.time()
        if not force and (now - self.title_last_fetched.get(conv_id, 0.0)) < 10.0:
            return
        if not os.path.exists(LS_ENV_FILE):
            return
        try:
            with open(LS_ENV_FILE, "r", encoding="utf-8") as f:
                env = json.load(f)
            address = env.get("address", "")
            token = env.get("token", "")
        except Exception:
            return
        if not address or not token:
            return

        self.title_in_flight.add(conv_id)
        self.title_last_fetched[conv_id] = now

        def worker():
            resolved = ""
            try:
                req = urllib.request.Request(
                    f"http://{address}/product.v1.ConversationService/GetConversation",
                    data=json.dumps({"conversationId": conv_id}).encode("utf-8"),
                    headers={
                        "Content-Type": "application/json",
                        "Connect-Protocol-Version": "1",
                        "x-antigravity-csrf-token": token,
                    },
                )
                with urllib.request.urlopen(req, timeout=2.0) as resp:
                    root = json.loads(resp.read().decode("utf-8"))
                conv = root.get("conversation", root) if isinstance(root, dict) else {}
                ann = conv.get("annotations") or {}
                st = conv.get("state") or {}
                resolved = (ann.get("title") or st.get("summary") or "").strip()
            except Exception:
                pass
            self.title_signals.resolved.emit(conv_id, resolved)

        threading.Thread(target=worker, daemon=True).start()

    def _on_title_resolved(self, conv_id: str, title: str) -> None:
        self.title_in_flight.discard(conv_id)
        if not title:
            return
        changed = (self.title_cache.get(conv_id) != title)
        self.title_cache[conv_id] = title
        updated_any = False
        for s in self.sessions.values():
            if s.base_id == conv_id and s.conversation_title != title:
                s.conversation_title = title
                updated_any = True
        if changed or updated_any:
            self._refresh_cards()
            self._save_persisted_sessions()

    def _show_pet_chat(self, text: str, duration: float) -> None:
        now = time.time()
        self.sessions["pet-chat"] = ConversationSession(
            id="pet-chat",
            phase="custom",
            body=text,
            color=QColor(107, 199, 250),
            started_at=now,
            updated_at=now,
            expires_at=now + duration,
        )
        self._refresh_cards()

    def _set_transient_anim(self, new_state: str, duration: float) -> None:
        self._transition(new_state)
        self.anim_override_until = time.time() + duration

    def _transition(self, new_state: str) -> None:
        if self.state != new_state:
            self.state = new_state
            self.frame_index = 0
        self.update()

    def _friendly_tool_label(self, tool: str) -> str:
        mapping = {
            "run_command": "执行命令",
            "edit_file": "修改代码",
            "write_file": "写入文件",
            "read_file": "阅读文件",
            "search_web": "联网搜索",
            "invoke_subagent": "调度子代理",
        }
        return mapping.get(tool, f"调用 {tool}" if tool else "执行工具")

    def _handle_hook_event(self, ev: dict) -> None:
        now = time.time()
        self.last_activity_at = now
        self.next_autonomous_switch_at = now + 8.0

        conv_id = ev.get("conversationId") or "default"
        if conv_id not in ("default", "custom-notice") and not conv_id.startswith("demo-"):
            self._fetch_title_if_needed(conv_id)

        session = self.sessions.get(conv_id)
        if session is None:
            session = ConversationSession(
                id=conv_id,
                conversation_title=self.title_cache.get(conv_id),
                workspace_name=ev.get("workspaceName"),
                topic=ev.get("lastUserInput"),
                phase="thinking",
                body="",
                color=color_for_conversation(conv_id),
                started_at=now,
                updated_at=now,
            )
        if conv_id in self.title_cache:
            session.conversation_title = self.title_cache[conv_id]
        if ev.get("workspaceName"):
            session.workspace_name = ev["workspaceName"]
        if ev.get("lastUserInput"):
            session.topic = ev["lastUserInput"]
        session.updated_at = now

        event_name = ev.get("event", "")
        tool = ev.get("tool") or ""
        tool_call_id = ev.get("toolCallId")

        if event_name == "SessionStart":
            session.phase = "custom"
            session.body = "新会话已开启，随时待命！"
            session.expires_at = now + 4.0
            self.sessions[conv_id] = session
            self._set_transient_anim("wave", 2.2)

        elif event_name == "PreInvocation":
            if session.phase not in ("thinking", "working"):
                session.started_at = now
            session.phase = "thinking"
            session.body = "正在分析与思考方案…"
            session.code_preview = None
            session.options = []
            session.approval_request_id = None
            session.expires_at = now + 600.0
            self.sessions[conv_id] = session

        elif event_name == "PreToolUse":
            if session.phase not in ("thinking", "working"):
                session.started_at = now
            if tool == "ask_question" or ev.get("isQuestion"):
                ask_key = f"ask::{conv_id}::{tool_call_id or 'q'}"
                qs = ev.get("questions") or []
                if qs:
                    body = qs[0].get("question", "")
                    opts = qs[0].get("options", [])
                elif ev.get("detail"):
                    body = ev["detail"]
                    opts = []
                else:
                    body = "有一个问题需要你确认，点击切回 Antigravity 回复。"
                    opts = []
                self.sessions[ask_key] = ConversationSession(
                    id=ask_key,
                    conversation_title=session.conversation_title or self.title_cache.get(conv_id),
                    workspace_name=session.workspace_name,
                    topic=session.topic,
                    phase="asking",
                    body=body,
                    options=opts,
                    color=session.color,
                    started_at=now,
                    updated_at=now,
                    expires_at=None,
                )
                play_sound("pop", self.sound_enabled)
            elif ev.get("needsApproval") and ev.get("requestId"):
                req_id = ev["requestId"]
                auth_key = f"auth::{conv_id}::{tool_call_id or req_id}"
                self.sessions[auth_key] = ConversationSession(
                    id=auth_key,
                    conversation_title=session.conversation_title or self.title_cache.get(conv_id),
                    workspace_name=session.workspace_name,
                    topic=session.topic,
                    phase="approval",
                    body=ev.get("detail") or "请求授权（仅本次有效）",
                    code_preview=ev.get("commandLine"),
                    approval_request_id=req_id,
                    color=session.color,
                    started_at=now,
                    updated_at=now,
                    expires_at=None,
                )
                play_sound("pop", self.sound_enabled)
            elif tool not in ("update_steps", "update_focus"):
                session.phase = "working"
                session.code_preview = None
                session.options = []
                session.approval_request_id = None
                base_lbl = self._friendly_tool_label(tool)
                session.body = f"{base_lbl}：{ev['detail']}" if ev.get("detail") else f"{base_lbl}…"
                session.expires_at = now + 600.0
                self.sessions[conv_id] = session

        elif event_name == "PostToolUse":
            if tool_call_id:
                auth_key = f"auth::{conv_id}::{tool_call_id}"
                existing = self.sessions.get(auth_key)
                if existing and existing.phase == "done":
                    min_until = existing.updated_at + 1.0
                    if now < min_until:
                        existing.expires_at = min_until
                    else:
                        self.sessions.pop(auth_key, None)
                else:
                    self.sessions.pop(auth_key, None)
                self.sessions.pop(f"ask::{conv_id}::{tool_call_id}", None)

            if ev.get("error"):
                session.phase = "error"
                session.body = f"工具执行报错：{str(ev['error'])[:64]}"
                session.expires_at = now + 12.0
                self.sessions[conv_id] = session

        elif event_name == "Stop":
            for k in list(self.sessions.keys()):
                if k.startswith(f"auth::{conv_id}::") or k.startswith(f"ask::{conv_id}::"):
                    self.sessions.pop(k, None)
            reason = ev.get("terminationReason") or "NO_TOOL_CALL"
            if reason == "NO_TOOL_CALL":
                if ev.get("fullyIdle") is False:
                    session.phase = "working"
                    session.body = "后台任务 / 测试仍在运行中…"
                    session.expires_at = now + 1800.0
                    self.sessions[conv_id] = session
                else:
                    session.phase = "done"
                    session.body = ev.get("message") or "任务已完成！点击查看结果。"
                    session.expires_at = now + 15.0
                    self.sessions[conv_id] = session
                    self._set_transient_anim("hop", 3.5)
                    play_sound("done", self.sound_enabled)
            elif reason == "TERMINAL_STEP_TYPE":
                session.phase = "asking"
                session.body = "方案或步骤已就绪，等你确认后继续。"
                session.expires_at = None
                self.sessions[conv_id] = session
                self._set_transient_anim("wave", 2.5)
                play_sound("pop", self.sound_enabled)
            elif reason == "ERROR":
                session.phase = "error"
                session.body = "执行遇到错误，需要你查看一下！"
                session.expires_at = now + 20.0
                self.sessions[conv_id] = session
                self._set_transient_anim("alert", 4.5)
                play_sound("error", self.sound_enabled)
            elif reason == "USER_CANCELED":
                self.sessions.pop(conv_id, None)
            else:
                session.phase = "asking"
                session.body = f"已暂停（{reason}），等你下一步指示。"
                session.expires_at = now + 20.0
                self.sessions[conv_id] = session
                self._set_transient_anim("alert", 3.5)
                play_sound("pop", self.sound_enabled)

        elif ev.get("message"):
            session.phase = "custom"
            session.body = ev["message"]
            session.expires_at = now + 6.0
            self.sessions[conv_id] = session
            self._set_transient_anim("wave", 2.5)
            play_sound("pop", self.sound_enabled)

        self._refresh_cards()
        self._save_persisted_sessions()
        self._sync_anim_to_sessions()

    def _handle_approval_action(self, card_id: str, request_id: str, decision: str) -> None:
        write_approval_reply(request_id, decision)
        now = time.time()
        s = self.sessions.get(card_id)
        if not s:
            return
        was_write = ("写入" in s.body) or ("修改" in s.body)
        s.approval_request_id = None
        s.updated_at = now

        if decision == "allow":
            play_sound("pop", self.sound_enabled)
            if card_id.startswith("demo-"):
                s.phase = "working"
                s.body = "✓ 已单次同意，正在执行…"
                s.code_preview = None
                s.expires_at = now + 10.0
                self._set_transient_anim("working", 1.5)
                QTimer.singleShot(1200, lambda cid=card_id: self._finish_demo_card(cid))
            else:
                s.phase = "done"
                s.body = "✓ 已单次同意，等待执行…"
                s.expires_at = now + 2.0
                self._set_transient_anim("working", 1.5)
                QTimer.singleShot(1400, lambda cid=card_id, ww=was_write: self._post_allow_check(cid, ww))
        else:
            play_sound("pop", self.sound_enabled)
            s.phase = "error"
            s.code_preview = None
            s.body = "✕ 已拒绝本次操作。"
            s.expires_at = now + 2.5
            self._set_transient_anim("wave", 1.5)

        self._refresh_cards()
        self._save_persisted_sessions()
        self._sync_anim_to_sessions()

    def _finish_demo_card(self, card_id: str) -> None:
        s = self.sessions.get(card_id)
        if not s:
            return
        s.phase = "done"
        s.body = "演示命令已单次放行并完成！"
        s.expires_at = time.time() + 3.0
        s.updated_at = time.time()
        self._set_transient_anim("hop", 1.8)
        self._refresh_cards()
        self._sync_anim_to_sessions()

    def _post_allow_check(self, card_id: str, was_write: bool) -> None:
        s = self.sessions.get(card_id)
        if not s:
            return
        if was_write:
            s.phase = "approval"
            s.approval_request_id = None
            s.body = "Antigravity 正在请求该路径写权限，请点击切回确认"
            s.expires_at = None
        else:
            s.phase = "working"
            s.approval_request_id = None
            s.body = "命令执行中（如有原生弹窗可点击切回 ↗）"
            s.expires_at = time.time() + 600.0
        s.updated_at = time.time()
        self._refresh_cards()
        self._sync_anim_to_sessions()

    def _sync_anim_to_sessions(self) -> None:
        if self.dragging:
            return
        if self.anim_override_until and time.time() < self.anim_override_until:
            return
        self.anim_override_until = None
        phases = {s.phase for s in self.sessions.values()}
        if phases & {"asking", "approval", "error"}:
            self._transition("alert")
        elif "working" in phases:
            self._transition("working")
        elif "thinking" in phases:
            self._transition("thinking")
        elif self.state in ("thinking", "working", "alert"):
            self._transition("idle")

    def _refresh_cards(self) -> None:
        now = time.time()
        dots = "." * (int(now * 2) % 3 + 1)
        urgent_convs = {s.base_id for k, s in self.sessions.items() if k.startswith("auth::") or k.startswith("ask::")}
        visible = [
            s for s in self.sessions.values()
            if not (not s.id.startswith("auth::") and not s.id.startswith("ask::") and s.id in urgent_convs)
        ]
        visible.sort(key=lambda s: (PHASE_PRIORITY.get(s.phase, 0), s.updated_at), reverse=True)

        built: List[BubbleCard] = []
        for s in visible[:4]:
            elapsed = max(0, int(now - s.started_at))
            elapsed_str = f"{elapsed // 60}m{elapsed % 60}s" if elapsed >= 60 else f"{elapsed}s"
            if s.phase == "thinking":
                built.append(BubbleCard(s.id, "💭", s.display_header, f"思考中{dots} {elapsed_str}", s.body, s.color))
            elif s.phase == "working":
                built.append(BubbleCard(s.id, "⚙️", s.display_header, f"执行中{dots} {elapsed_str}", s.body, s.color))
            elif s.phase == "asking":
                built.append(BubbleCard(
                    s.id, "💬", s.display_header, "等待回复", s.body, QColor(255, 204, 0),
                    options=s.options, footer_hint="点击切回 Antigravity 回复 ↗", is_urgent=True
                ))
            elif s.phase == "approval":
                built.append(BubbleCard(
                    s.id, "🔐", s.display_header,
                    "单次授权" if s.approval_request_id else "等待确认",
                    s.body, QColor(255, 149, 0),
                    code_preview=s.code_preview,
                    approval_request_id=s.approval_request_id,
                    footer_hint=None if s.approval_request_id else "已转交 Antigravity，点击切回确认 ↗",
                    is_urgent=True,
                    is_clickable_to_open_app=(s.approval_request_id is None),
                ))
            elif s.phase == "done":
                built.append(BubbleCard(
                    s.id, "✨", s.display_header, "已完成", s.body, QColor(52, 199, 89),
                    footer_hint="点击切回 Antigravity 查看 ↗"
                ))
            elif s.phase == "error":
                built.append(BubbleCard(
                    s.id, "❗️", s.display_header, "出错", s.body, QColor(255, 59, 48),
                    footer_hint="点击切回 Antigravity 排查 ↗", is_urgent=True
                ))
            else:
                built.append(BubbleCard(s.id, "🦊", s.display_header, "", s.body, s.color, is_clickable_to_open_app=False))

        self.cards = built
        self._sync_panel_height()
        self._recompute_layout()
        self.update()

    def _measure_card_height(self, card: BubbleCard, card_w: float) -> float:
        inner_w = int(card_w - 22)
        h = 8 + 18
        if card.body:
            fm = QFontMetrics(QFont("Microsoft YaHei UI", 9))
            r = fm.boundingRect(0, 0, inner_w, 120, Qt.TextFlag.TextWordWrap, card.body)
            h += r.height() + 5
        if card.code_preview:
            fm = QFontMetrics(QFont("Consolas", 8))
            r = fm.boundingRect(0, 0, inner_w - 10, 60, Qt.TextFlag.TextWrapAnywhere, card.code_preview)
            h += r.height() + 10
        if card.options:
            fm = QFontMetrics(QFont("Microsoft YaHei UI", 8))
            for i, opt in enumerate(card.options):
                r = fm.boundingRect(0, 0, inner_w - 10, 40, Qt.TextFlag.TextWordWrap, f"{i + 1}. {opt}")
                h += r.height() + 6
        if card.approval_request_id:
            h += 28
        elif card.footer_hint:
            h += 15
        return max(44.0, h + 7)

    def required_height(self) -> int:
        base_h = self.sprite_size.height() + 14
        if not self.cards:
            return base_h
        card_w = self.panel_width - 14
        total = base_h + 6
        for card in self.cards:
            ch = self._measure_card_height(card, card_w)
            if total + ch + 6 > self.max_panel_height:
                break
            total += ch + 6
        return min(self.max_panel_height, int(math.ceil(total + 4)))

    def _sync_panel_height(self) -> None:
        target_h = self.required_height()
        if abs(self.height() - target_h) > 1:
            bottom_y = self.y() + self.height()
            self.resize(self.panel_width, target_h)
            self.move(self.x(), bottom_y - target_h)

    def _recompute_layout(self) -> None:
        self.hit_boxes.clear()
        if not self.cards:
            return
        card_w = self.width() - 14.0
        card_x = 7.0
        gap = 6.0
        cursor_bottom = self._sprite_rect().top() - 8.0

        for card in self.cards:
            ch = self._measure_card_height(card, card_w)
            top = cursor_bottom - ch
            if top < 4.0:
                break
            rect = QRectF(card_x, top, card_w, ch)
            close_rect = QRectF(rect.right() - 20, rect.top() + 5, 16, 16)
            app_rect = den_rect = None
            if card.approval_request_id:
                btn_h = 22.0
                btn_y = rect.bottom() - btn_h - 6.0
                inner_x = rect.left() + 13.0
                inner_w = rect.width() - 21.0
                btn_w = (inner_w - 6.0) / 2.0
                app_rect = QRectF(inner_x, btn_y, btn_w, btn_h)
                den_rect = QRectF(inner_x + btn_w + 6.0, btn_y, btn_w, btn_h)
            self.hit_boxes.append(CardHitBox(
                card_id=card.id,
                card_rect=rect,
                close_rect=close_rect,
                approve_rect=app_rect,
                deny_rect=den_rect,
                approval_request_id=card.approval_request_id,
                is_clickable_to_open_app=card.is_clickable_to_open_app,
            ))
            cursor_bottom = top - gap

    def paintEvent(self, _event) -> None:
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)

        # Draw pixel-art sprite with nearest-neighbor scaling
        s_rect = self._sprite_rect()
        if self.sheet:
            row, _ = PET_STATES.get(self.state, (0, 0.28))
            frames = self.sheet.frames(row)
            if frames:
                pm = frames[min(self.frame_index, len(frames) - 1)]
                scaled = pm.scaled(
                    int(s_rect.width()), int(s_rect.height()),
                    Qt.AspectRatioMode.IgnoreAspectRatio,
                    Qt.TransformationMode.FastTransformation,
                )
                p.drawPixmap(int(s_rect.left()), int(s_rect.top()), scaled)

        for idx, box in enumerate(self.hit_boxes):
            if idx < len(self.cards):
                self._draw_card(p, self.cards[idx], box, draw_tail=(idx == 0))
        p.end()

    def _draw_card(self, p: QPainter, card: BubbleCard, box: CardHitBox, draw_tail: bool) -> None:
        rect = box.card_rect
        bg = QColor(36, 33, 51, 242) if card.is_urgent else QColor(26, 31, 43, 236)
        border = QColor(card.accent_color)
        border.setAlpha(230 if card.is_urgent else 120)

        p.setBrush(bg)
        p.setPen(QPen(border, 1.4 if card.is_urgent else 1.0))
        p.drawRoundedRect(rect, 10, 10)

        if draw_tail:
            mid_x = self.width() / 2.0
            tail = QPainterPath()
            tail.moveTo(mid_x - 5, rect.bottom() - 1)
            tail.lineTo(mid_x + 5, rect.bottom() - 1)
            tail.lineTo(mid_x, rect.bottom() + 6)
            tail.closeSubpath()
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(bg)
            p.drawPath(tail)

        # Left accent bar
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(card.accent_color)
        p.drawRoundedRect(QRectF(rect.left() + 4.5, rect.top() + 7, 3.0, rect.height() - 14), 1.5, 1.5)

        content_x = rect.left() + 13.0
        content_w = rect.width() - 21.0
        y = rect.top() + 7.0

        # Close button
        p.setPen(QColor(255, 255, 255, 145))
        p.setFont(QFont("Segoe UI", 10))
        p.drawText(box.close_rect, Qt.AlignmentFlag.AlignCenter, "×")

        # Status tag
        status_font = QFont("Segoe UI", 8, QFont.Weight.DemiBold)
        p.setFont(status_font)
        status_w = QFontMetrics(status_font).horizontalAdvance(card.status_tag)
        status_x = max(content_x + 70, box.close_rect.left() - status_w - 5)
        p.setPen(card.accent_color)
        p.drawText(QRectF(status_x, y, status_w + 4, 15), Qt.AlignmentFlag.AlignVCenter, card.status_tag)

        # Header title
        hdr_font = QFont("Microsoft YaHei UI", 8.5, QFont.Weight.Bold)
        p.setFont(hdr_font)
        p.setPen(QColor(255, 255, 255, 242))
        hdr_w = max(50.0, status_x - content_x - 4)
        hdr_text = f"{card.icon} {card.header}" if card.icon else card.header
        elided = QFontMetrics(hdr_font).elidedText(hdr_text, Qt.TextElideMode.ElideRight, int(hdr_w))
        p.drawText(QRectF(content_x, y, hdr_w, 16), Qt.AlignmentFlag.AlignVCenter, elided)
        y += 19.0

        # Body
        if card.body:
            body_font = QFont("Microsoft YaHei UI", 9)
            p.setFont(body_font)
            p.setPen(QColor(255, 255, 255, 230))
            br = QFontMetrics(body_font).boundingRect(0, 0, int(content_w), 120, Qt.TextFlag.TextWordWrap, card.body)
            p.drawText(QRectF(content_x, y, content_w, br.height() + 2), Qt.TextFlag.TextWordWrap, card.body)
            y += br.height() + 5.0

        # Command / path code preview
        if card.code_preview:
            code_font = QFont("Consolas", 8)
            p.setFont(code_font)
            cr = QFontMetrics(code_font).boundingRect(0, 0, int(content_w - 10), 60, Qt.TextFlag.TextWrapAnywhere, card.code_preview)
            box_r = QRectF(content_x, y, content_w, cr.height() + 6)
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(QColor(0, 0, 0, 82))
            p.drawRoundedRect(box_r, 5, 5)
            p.setPen(QColor(250, 224, 166))
            p.drawText(QRectF(content_x + 5, y + 3, content_w - 10, cr.height() + 2), Qt.TextFlag.TextWrapAnywhere, card.code_preview)
            y += cr.height() + 10.0

        # Options
        if card.options:
            opt_font = QFont("Microsoft YaHei UI", 8)
            p.setFont(opt_font)
            for i, opt in enumerate(card.options):
                txt = f"{i + 1}. {opt}"
                or_ = QFontMetrics(opt_font).boundingRect(0, 0, int(content_w - 10), 40, Qt.TextFlag.TextWordWrap, txt)
                p.setPen(Qt.PenStyle.NoPen)
                p.setBrush(QColor(255, 255, 255, 22))
                p.drawRoundedRect(QRectF(content_x, y, content_w, or_.height() + 4), 4, 4)
                p.setPen(QColor(220, 235, 255))
                p.drawText(QRectF(content_x + 5, y + 2, content_w - 10, or_.height() + 2), Qt.TextFlag.TextWordWrap, txt)
                y += or_.height() + 6.0

        # Buttons or footer hint
        if box.approve_rect and box.deny_rect:
            self._draw_button(p, box.approve_rect, "✓ 本次同意", QColor(41, 158, 92, 242))
            self._draw_button(p, box.deny_rect, "✕ 拒绝", QColor(184, 56, 61, 235))
        elif card.footer_hint:
            p.setFont(QFont("Microsoft YaHei UI", 8))
            p.setPen(card.accent_color)
            p.drawText(QRectF(content_x, rect.bottom() - 18, content_w, 14), Qt.AlignmentFlag.AlignVCenter, card.footer_hint)

    @staticmethod
    def _draw_button(p: QPainter, rect: QRectF, text: str, fill: QColor) -> None:
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(fill)
        p.drawRoundedRect(rect, 6, 6)
        p.setPen(QColor(255, 255, 255))
        p.setFont(QFont("Microsoft YaHei UI", 8.5, QFont.Weight.Bold))
        p.drawText(rect, Qt.AlignmentFlag.AlignCenter, text)

    def mousePressEvent(self, event) -> None:
        pos = event.position()
        if event.button() == Qt.MouseButton.RightButton:
            self._build_menu().exec(event.globalPosition().toPoint())
            return

        if event.button() != Qt.MouseButton.LeftButton:
            return

        for box in self.hit_boxes:
            if box.approval_request_id:
                if box.approve_rect and box.approve_rect.contains(pos):
                    self._handle_approval_action(box.card_id, box.approval_request_id, "allow")
                    return
                if box.deny_rect and box.deny_rect.contains(pos):
                    self._handle_approval_action(box.card_id, box.approval_request_id, "deny")
                    return
            if box.close_rect.adjusted(-4, -4, 4, 4).contains(pos):
                s = self.sessions.pop(box.card_id, None)
                if s and s.approval_request_id:
                    write_approval_reply(s.approval_request_id, "force_ask")
                self._refresh_cards()
                self._save_persisted_sessions()
                self._sync_anim_to_sessions()
                return
            if box.card_rect.contains(pos):
                if box.is_clickable_to_open_app:
                    activate_antigravity_window()
                s = self.sessions.get(box.card_id)
                if s and s.phase in ("done", "custom", "error"):
                    self.sessions.pop(box.card_id, None)
                    self._refresh_cards()
                    self._save_persisted_sessions()
                return

        if self._sprite_rect().adjusted(-6, -4, 6, 4).contains(pos):
            self.did_drag = False
            self.drag_start_global = event.globalPosition().toPoint()
            self.drag_start_pos = self.pos()

    def mouseMoveEvent(self, event) -> None:
        if self.drag_start_global is None or self.drag_start_pos is None:
            return
        delta = event.globalPosition().toPoint() - self.drag_start_global
        if not self.did_drag and math.hypot(delta.x(), delta.y()) > 4:
            self.did_drag = True
            self.dragging = True
            self._transition("hop")
        if self.did_drag:
            self.move(self.drag_start_pos + delta)

    def mouseReleaseEvent(self, _event) -> None:
        if self.did_drag:
            self.did_drag = False
            self.dragging = False
            self.last_activity_at = time.time()
            self._sync_anim_to_sessions()
        elif self.drag_start_global is not None:
            self.last_activity_at = time.time()
            self._set_transient_anim(random.choice(["hop", "wave"]), 1.8)
            self._show_pet_chat(random.choice(PET_CLICK_LINES), 3.0)
        self.drag_start_global = None
        self.drag_start_pos = None

    def _tick(self) -> None:
        now = time.time()
        changed = False
        for cid in list(self.sessions.keys()):
            s = self.sessions[cid]
            if s.expires_at is not None and now >= s.expires_at:
                if s.approval_request_id:
                    write_approval_reply(s.approval_request_id, "force_ask")
                    s.approval_request_id = None
                    s.expires_at = None
                    s.updated_at = now
                else:
                    self.sessions.pop(cid, None)
                changed = True

        has_timer = any(s.phase in ("thinking", "working") for s in self.sessions.values())
        if changed or (has_timer and now - self.last_card_refresh_tick >= 0.5):
            self.last_card_refresh_tick = now
            self._refresh_cards()
            if changed:
                self._save_persisted_sessions()

        # Periodically refresh titles for displayed conversations (10s TTL inside helper)
        for s in list(self.sessions.values()):
            cid = s.base_id
            if cid not in ("default", "custom-notice", "pet-chat") and not cid.startswith("demo-"):
                self._fetch_title_if_needed(cid)

        if self.anim_override_until and now >= self.anim_override_until:
            self.anim_override_until = None
            self._sync_anim_to_sessions()

        has_active = any(s.phase in ("thinking", "working", "asking", "approval") for s in self.sessions.values())
        if not self.dragging and self.anim_override_until is None and not has_active:
            if now - self.last_activity_at > 120 and self.state != "sleep":
                self._transition("sleep")
            elif self.state != "sleep" and now >= self.next_autonomous_switch_at:
                if self.wander_enabled and self.state == "idle" and random.random() < 0.45:
                    self._transition(random.choice(["walkLeft", "walkRight"]))
                    self.next_autonomous_switch_at = now + random.uniform(2.2, 4.5)
                else:
                    self._transition("idle")
                    self.next_autonomous_switch_at = now + random.uniform(5.0, 11.0)

        if not self.dragging and self.state in ("walkLeft", "walkRight"):
            screen = QApplication.primaryScreen().availableGeometry()
            nx = self.x() + (1 if self.state == "walkRight" else -1)
            if nx >= screen.right() - self.width() - 10:
                nx = screen.right() - self.width() - 10
                self._transition("walkLeft")
            elif nx <= screen.left() + 10:
                nx = screen.left() + 10
                self._transition("walkRight")
            self.move(nx, self.y())

        row, interval = PET_STATES.get(self.state, (0, 0.28))
        if now - self.last_frame_tick >= interval:
            self.last_frame_tick = now
            if self.sheet:
                frames = self.sheet.frames(row)
                if frames:
                    if self.state == "sleep":
                        if self.frame_index < 2:
                            self.frame_index += 1
                        elif len(frames) > 3:
                            self.frame_index = 2 if self.frame_index == 3 else 3
                        else:
                            self.frame_index = len(frames) - 1
                    else:
                        self.frame_index = (self.frame_index + 1) % len(frames)
                    self.update()


def main() -> None:
    app = QApplication(sys.argv)
    app.setQuitOnLastWindowClosed(False)
    win = AgyPetWindow()
    win.show()
    sys.exit(app.exec())


if __name__ == "__main__":
    main()
