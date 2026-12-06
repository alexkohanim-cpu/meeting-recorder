"""Meeting Recorder: record a meeting, find it again later, copy or send the transcript.

Runs on Linux (Ubuntu, Fedora), Windows and macOS with Qt (PySide6). Layout: a library of past
meetings on the left, the selected meeting (or the live recording) on the right. Listing and search
live in library.py, recording in capture.py; transcription runs in engine.py as a separate process
so this window never freezes.
"""
import argparse
import bisect
import getpass
import json
import os
import shlex
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

from PySide6.QtCore import QEvent, QObject, QPoint, QRect, QSize, Qt, QTimer, QUrl, Signal
from PySide6.QtGui import (QColor, QFont, QGuiApplication, QIcon, QKeySequence, QPalette,
                           QShortcut, QTextCharFormat, QTextCursor, QTextFormat)
from PySide6.QtNetwork import QLocalServer, QLocalSocket
from PySide6.QtWidgets import (QAbstractItemView, QApplication, QCheckBox, QComboBox, QCompleter, QDialog,
                               QFileDialog, QFrame, QHBoxLayout, QLabel, QLayout, QLineEdit, QListWidget,
                               QListWidgetItem, QMainWindow, QMenu, QMessageBox, QProgressBar, QPushButton,
                               QSizePolicy, QSlider, QSpinBox, QSplitter, QStackedWidget, QTextEdit, QToolButton,
                               QVBoxLayout, QWidget)

import capture
import engine
import portable
import tidy
import voices as voicelib
from library import (Library, SearchIndex, clock, default_title, display_names, export_markdown, group_of,
                     parse_started, read_data, when_text, write_data, is_brief, people_text)

HERE = Path(__file__).resolve().parent
NOTES = portable.notes_dir()
engine.NOTES = NOTES  # recordings and imports land where the library looks
NAVY, TEAL = "#003462", "#00B7A3"
SPEAKER_COLORS = ["#003462", "#0A8F82", "#B4501A", "#6B3FA0", "#B02A5B", "#3F6F1F", "#8A6A00", "#1F6FB2"]
STATE_FILE = portable.config_dir() / "state.json"
TIPS = ("Tell the room you are recording. California requires everyone's consent for a confidential "
        "conversation.")

STYLE = f"""
QWidget {{ font-size: 10pt; }}
#header {{ background: #ffffff; border-bottom: 1px solid #d9dde1; }}
#sidebar {{ background: #f6f7f8; border-right: 1px solid #d9dde1; }}
#sidebar QLineEdit {{ margin: 10px 10px 6px 10px; padding: 5px 8px; border: 1px solid #cfd5da; border-radius: 6px;
                      background: #ffffff; }}
QListWidget#meetings {{ background: #f6f7f8; border: none; outline: 0; }}
QListWidget#meetings::item {{ border-bottom: 1px solid #e6e9ec; }}
QListWidget#meetings::item:selected {{ background: #e3e9f0; border-left: 3px solid {TEAL}; }}
QLabel#groupHeader {{ font-size: 8.5pt; font-weight: bold; color: #6b7680; padding: 10px 14px 2px 14px; }}
QLabel#rowTitle {{ font-weight: bold; font-size: 10.5pt; color: #1c252e; }}
QLabel#rowSub {{ font-size: 9pt; color: #66717b; }}
QLabel#rowSnippet {{ font-size: 9pt; color: #3c4a56; font-style: italic; }}
QLabel[pill="ok"] {{ background: #e3f6f3; color: #0a6d62; }}
QLabel[pill="warn"] {{ background: #fff0d6; color: #8a5a00; }}
QLabel[pill="busy"] {{ background: #dbe7f3; color: {NAVY}; }}
QLabel[pill="rec"] {{ background: #fde1e1; color: #b3261e; }}
QLabel[pill="wait"] {{ background: #eceff1; color: #55616b; }}
QLabel#pill {{ font-size: 8pt; font-weight: bold; padding: 1px 8px; border-radius: 8px; }}
QPushButton#record {{ background: #d93025; color: white; font-weight: bold; font-size: 11pt; padding: 6px 22px;
                      border-radius: 16px; border: none; }}
QPushButton#record:hover {{ background: #e8453a; }}
QPushButton#record[recording="true"] {{ background: #7f1d17; }}
QLineEdit#meetingTitle {{ font-size: 20pt; font-weight: bold; color: {NAVY}; border: none; background: transparent;
                          padding: 2px 4px; }}
QLineEdit#meetingTitle:focus {{ background: #ffffff; border-bottom: 2px solid {TEAL}; }}
QLabel#meta {{ color: #66717b; }}
QPushButton#chip {{ border-radius: 13px; padding: 3px 10px; background: #eef1f3; border: 1px solid #d9dde1; }}
QPushButton#chip:hover {{ background: #e1e6ea; }}
QPushButton#flat {{ border: none; background: transparent; color: {NAVY}; padding: 3px 6px; text-align: left; }}
QPushButton#flat:hover {{ background: #eef1f3; }}
QTextEdit#transcript {{ font-size: 12pt; border: none; background: #ffffff; color: #1c252e; }}
#player {{ background: #f6f7f8; border-top: 1px solid #d9dde1; }}
#actionBar {{ border-top: 1px solid #e6e9ec; border-bottom: 1px solid #e6e9ec; }}
QPushButton#finish {{ background: {NAVY}; color: white; font-weight: bold; border: none; padding: 6px 16px;
                      border-radius: 5px; }}
QPushButton#finish:hover {{ background: #0a4a85; }}
QPushButton#finish:disabled {{ background: #aab8c6; }}
QPushButton#danger {{ color: #b3261e; }}
QLabel#bigTimer {{ font-size: 44pt; font-weight: bold; color: {NAVY}; }}
QLabel#recDot {{ color: #d93025; font-size: 12pt; font-weight: bold; }}
QProgressBar {{ border: none; border-radius: 5px; background: #e6e9ec; max-height: 10px; text-align: center; }}
QProgressBar::chunk {{ border-radius: 5px; background: {TEAL}; }}
QLabel#hintTitle {{ font-size: 18pt; font-weight: bold; color: {NAVY}; }}
QLabel#hint {{ font-size: 11pt; color: #55616b; }}
#toast {{ background: #17212b; border-radius: 10px; }}
#toast QLabel {{ color: #ffffff; }}
#toast QPushButton {{ color: {TEAL}; background: transparent; border: none; font-weight: bold; }}
#errBox {{ background: #fdecea; border: 1px solid #f3b8b3; border-radius: 8px; }}
#warnBox {{ background: #fff6e0; border: 1px solid #f0d28a; border-radius: 8px; }}
#jobStrip {{ background: #e8f0f8; }}
QToolButton::menu-indicator {{ image: none; width: 0; }}
QToolButton {{ border: 1px solid #d9dde1; border-radius: 6px; padding: 3px 8px; font-size: 13pt; }}
#popup {{ background: #ffffff; border: 1px solid #c9d0d6; border-radius: 8px; }}
"""


# ---------------------------------------------------------------------------- helpers

def load_state():
    try:
        return json.loads(STATE_FILE.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def save_state(state):
    try:
        STATE_FILE.parent.mkdir(parents=True, exist_ok=True)
        tmp = STATE_FILE.with_suffix(".tmp")
        tmp.write_text(json.dumps(state), encoding="utf-8")
        tmp.replace(STATE_FILE)
    except OSError:
        pass


def engine_command():
    override = os.environ.get("MEETING_ENGINE_CMD")  # tests only: a fake engine
    if override:
        return shlex.split(override)
    exe = Path(sys.executable)
    if exe.name.lower() == "pythonw.exe" and (exe.parent / "python.exe").exists():
        exe = exe.parent / "python.exe"  # a console-less window still needs the engine's output
    return [str(exe), str(HERE / "engine.py")]


def engine_env():
    return {**os.environ, "PYTHONIOENCODING": "utf-8", "MEETING_NOTES_DIR": str(NOTES)}


def esc(text):
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def label(text="", name=None, wrap=False, center=False, selectable=False):
    lbl = QLabel(text)
    if name:
        lbl.setObjectName(name)
    lbl.setWordWrap(wrap)
    if center:
        lbl.setAlignment(Qt.AlignHCenter | Qt.AlignVCenter)
    if selectable:
        lbl.setTextInteractionFlags(Qt.TextSelectableByMouse)
    return lbl


def hbox(*widgets, spacing=8, margins=(0, 0, 0, 0)):
    lay = QHBoxLayout()
    lay.setSpacing(spacing)
    lay.setContentsMargins(*margins)
    for w in widgets:
        if w == "stretch":
            lay.addStretch(1)
        else:
            lay.addWidget(w)
    return lay


def vbox(*widgets, spacing=8, margins=(0, 0, 0, 0)):
    lay = QVBoxLayout()
    lay.setSpacing(spacing)
    lay.setContentsMargins(*margins)
    for w in widgets:
        if w == "stretch":
            lay.addStretch(1)
        else:
            lay.addWidget(w)
    return lay


def ask(parent, title, text, ok_text, cancel_text="Cancel", danger=False):
    box = QMessageBox(QMessageBox.Warning if danger else QMessageBox.Question, title, title, parent=parent)
    box.setInformativeText(text)
    ok = box.addButton(ok_text, QMessageBox.AcceptRole)
    box.addButton(cancel_text, QMessageBox.RejectRole)
    box.exec()
    return box.clickedButton() is ok


class Bridge(QObject):
    """Hands work from background threads to the window's thread."""
    call = Signal(object)


BRIDGE = None


def meter_value(level):
    """0-1000 for a level meter on a decibel scale: quiet rooms show a little, talk most of the bar."""
    import math
    db = 20 * math.log10(max(level, 1e-6))
    return int(min(1.0, max(0.0, (db + 50) / 44)) * 1000)


def post(fn):
    BRIDGE.call.emit(fn)


class FlowLayout(QLayout):
    """Widgets left to right, wrapping onto new lines (the speaker chips)."""

    def __init__(self, spacing=6):
        super().__init__()
        self.items = []
        self.gap = spacing
        self.setContentsMargins(0, 0, 0, 0)

    def addItem(self, item):
        self.items.append(item)

    def count(self):
        return len(self.items)

    def itemAt(self, i):
        return self.items[i] if 0 <= i < len(self.items) else None

    def takeAt(self, i):
        return self.items.pop(i) if 0 <= i < len(self.items) else None

    def expandingDirections(self):
        return Qt.Orientations(0)

    def hasHeightForWidth(self):
        return True

    def heightForWidth(self, width):
        return self._place(QRect(0, 0, width, 0), dry=True)

    def setGeometry(self, rect):
        super().setGeometry(rect)
        self._place(rect, dry=False)

    def sizeHint(self):
        return self.minimumSize()

    def minimumSize(self):
        size = QSize()
        for item in self.items:
            size = size.expandedTo(item.minimumSize())
        return size

    def _place(self, rect, dry):
        x, y, line = rect.x(), rect.y(), 0
        for item in self.items:
            hint = item.sizeHint()
            if x + hint.width() > rect.right() and line > 0:
                x, y, line = rect.x(), y + line + self.gap, 0
            if not dry:
                item.setGeometry(QRect(QPoint(x, y), hint))
            x += hint.width() + self.gap
            line = max(line, hint.height())
        return y + line - rect.y()


class Popup(QFrame):
    """A small panel that closes when you click elsewhere (Qt's version of a popover)."""

    def __init__(self, parent):
        super().__init__(parent, Qt.Popup)
        self.setObjectName("popup")
        self.lay = vbox(spacing=4, margins=(10, 10, 10, 10))
        self.setLayout(self.lay)

    def show_at(self, global_pos):
        self.adjustSize()
        screen = QGuiApplication.screenAt(global_pos) or QGuiApplication.primaryScreen()
        area = screen.availableGeometry()
        x = min(global_pos.x(), area.right() - self.width())
        y = global_pos.y() if global_pos.y() + self.height() < area.bottom() else global_pos.y() - self.height()
        self.move(max(area.left(), x), max(area.top(), y))
        self.show()


def name_completer(parent):
    comp = QCompleter(sorted(set(voicelib.names()) | set(voicelib.staff_names()), key=str.lower), parent)
    comp.setCaseSensitivity(Qt.CaseInsensitive)
    return comp


def colored_button(text_html, name="flat"):
    """A button whose text has colour (a speaker's dot)."""
    btn = QPushButton()
    btn.setObjectName(name)
    lbl = QLabel(text_html)
    lbl.setTextFormat(Qt.RichText)
    lbl.setAttribute(Qt.WA_TransparentForMouseEvents)
    lay = hbox(lbl, margins=(8, 3, 8, 3))
    btn.setLayout(lay)
    btn.setMinimumSize(lbl.sizeHint() + QSize(18, 8))
    btn.setCursor(Qt.PointingHandCursor)
    btn.text_label = lbl
    return btn


class Job:
    """One engine run. Only one runs at a time; the rest wait in a queue."""

    def __init__(self, kind, args, folder=None, label=""):
        self.kind, self.args, self.folder, self.label = kind, args, folder, label
        self.frac, self.stage, self.proc = 0.0, "Starting", None
        self.snapshot = set()
        self.cancelled = False
        self.found = []  # suggest job: (meeting folder name, names suggested)


class Player:
    """Qt Multimedia around one audio file."""

    def __init__(self, on_error):
        from PySide6.QtMultimedia import QAudioOutput, QMediaDevices, QMediaPlayer
        self.QMediaPlayer = QMediaPlayer
        self.mp = QMediaPlayer()
        self.out = QAudioOutput()
        self.mp.setAudioOutput(self.out)
        # Qt keeps the output it started with; follow the system's choice instead, so headphones
        # that connect (or a speaker picked in the sound settings) get the sound, even mid-playback.
        self.devices = QMediaDevices()
        self.devices.audioOutputsChanged.connect(self.follow_default_output)
        if os.environ.get("MEETING_SILENT_PLAYER"):  # tests
            self.out.setVolume(0.0)
        self.path, self.ok, self._pending = None, True, None
        self.mp.errorOccurred.connect(lambda _e, text: text and on_error(text))
        self.mp.mediaStatusChanged.connect(self._status)

    def follow_default_output(self):
        from PySide6.QtMultimedia import QMediaDevices
        device = QMediaDevices.defaultAudioOutput()
        if not device.isNull() and device.id() != self.out.device().id():
            self.out.setDevice(device)

    @property
    def pipe(self):  # the window asks "is something loaded"
        return self.path is not None

    def _status(self, st):
        M = self.QMediaPlayer.MediaStatus
        if st in (M.LoadedMedia, M.BufferedMedia) and self._pending is not None:
            self.mp.setPosition(self._pending)
            self._pending = None
        elif st == M.EndOfMedia:
            self.mp.pause()
            self.mp.setPosition(0)

    def load(self, path):
        if path != self.path:
            self.mp.setSource(QUrl.fromLocalFile(str(path)))
            self.path = path
        return True

    def playing(self):
        return self.mp.playbackState() == self.QMediaPlayer.PlaybackState.PlayingState

    def play(self):
        self.mp.play()

    def pause(self):
        self.mp.pause()

    def seek(self, seconds):
        ms = int(max(0.0, seconds) * 1000)
        self._pending = ms
        self.mp.setPosition(ms)

    def position(self):
        return self.mp.position() / 1000 if self.path else None

    def stop(self):
        self.mp.stop()
        self.mp.setSource(QUrl())
        self.path, self._pending = None, None


class RowInfo:
    """What the list shows for one meeting (plain data; the row widgets are rebuilt from it)."""

    def __init__(self, meeting):
        self.m = meeting
        self.status, self.cls, self.secs = "", "ok", None
        self.matched, self.snippet = True, ""


class MeetingRow(QWidget):
    def __init__(self, meeting):
        super().__init__()
        self.m = meeting
        self.status_cls = None
        self.title = label("", "rowTitle")
        self.pill = label("", "pill")
        self.sub = label("", "rowSub")
        self.snip = label("", "rowSnippet")
        self.snip.hide()
        top = hbox(self.title, "stretch", self.pill)
        lay = vbox(spacing=2, margins=(14, 9, 14, 9))
        lay.addLayout(top)
        lay.addWidget(self.sub)
        lay.addWidget(self.snip)
        self.setLayout(lay)

    def update_row(self, meeting, status, cls, seconds=None):
        self.m = meeting
        self.title.setText(meeting.title)
        parts = [when_text(meeting.started)]
        secs = seconds if seconds is not None else meeting.seconds
        if secs is not None:
            parts.append(clock(secs))
        if meeting.speakers or meeting.brief:
            parts.append(people_text(meeting.speakers, meeting.brief))
        self.sub.setText(" · ".join(parts))
        self.pill.setText(status)
        if cls != self.status_cls:
            self.status_cls = cls
            self.pill.setProperty("pill", cls)
            self.pill.style().unpolish(self.pill)
            self.pill.style().polish(self.pill)

    def set_snippet(self, text):
        self.snip.setText(text)
        self.snip.setVisible(bool(text))


class TranscriptView(QTextEdit):
    """The transcript: click a time or a word to play from there, a name to change who said it."""

    def __init__(self, view):
        super().__init__()
        self.view = view
        self.setObjectName("transcript")
        self.setReadOnly(True)
        self.setTextInteractionFlags(Qt.TextSelectableByMouse | Qt.TextSelectableByKeyboard)
        self.setMouseTracking(True)
        self.viewport().setMouseTracking(True)
        self.document().setDocumentMargin(22)
        self.heads = []  # per turn: (name start, name end, time start, time end)
        self.word_pos = []  # per word: (start, end) document positions, when known

    def position_at(self, pos):
        cur = self.cursorForPosition(pos)
        rect = self.cursorRect(cur)
        if abs(rect.center().y() - pos.y()) > rect.height():  # below the last line
            return None
        return cur.position()

    def part_at(self, pos):
        """("time"|"name", turn index) or ("word", word index) or None."""
        p = self.position_at(pos)
        if p is None:
            return None
        starts = [h[0] for h in self.heads]
        k = bisect.bisect_right(starts, p) - 1
        if k >= 0:
            ns, ne, ts, te = self.heads[k]
            if ns <= p < ne:
                return "name", k
            if ts <= p < te:
                return "time", k
        if self.word_pos:
            i = bisect.bisect_right([w[0] for w in self.word_pos], p) - 1
            if i >= 0 and self.word_pos[i][0] <= p <= self.word_pos[i][1]:
                return "word", i
        return None

    def mouseMoveEvent(self, ev):
        super().mouseMoveEvent(ev)
        part = self.part_at(ev.position().toPoint())
        self.viewport().setCursor(Qt.PointingHandCursor if part and part[0] in ("name", "time")
                                  else Qt.IBeamCursor)

    def mouseReleaseEvent(self, ev):
        super().mouseReleaseEvent(ev)
        if ev.button() != Qt.LeftButton or self.textCursor().hasSelection():
            return
        part = self.part_at(ev.position().toPoint())
        if part:
            self.view.on_transcript_click(part, ev.globalPosition().toPoint())

    def contextMenuEvent(self, ev):
        menu = self.createStandardContextMenu()
        span = self.view.selected_words()
        if span:
            n = span[1] - span[0] + 1
            menu.addSeparator()
            act = menu.addAction(f"Who said these {n} word{'s' * (n != 1)}…")
            act.triggered.connect(lambda: self.view.pick_speaker_for_selection(span, ev.globalPos()))
        menu.exec(ev.globalPos())

    def keyPressEvent(self, ev):
        if ev.matches(QKeySequence.Copy) and not self.textCursor().hasSelection():
            self.view.copy_transcript()
            return
        super().keyPressEvent(ev)


# ---------------------------------------------------------------------------- main view

class MainView(QWidget):
    """Everything inside the window: library on the left, content on the right."""

    def __init__(self, window=None, state=None):
        super().__init__()
        self.win = window
        self.state = state or {}
        self.notes = NOTES
        self.lib = Library(self.notes)
        self.index = SearchIndex()
        self.rows = {}  # folder -> RowInfo
        self.row_widgets = {}  # folder -> the MeetingRow on screen now
        self.query = ""
        self.rec = None
        self.demo = None
        self.job = None
        self.queue = []
        self.errors = {}
        self.current = None
        self.page = "home"
        self.work_job = None
        self.cur_data = None
        self.cur_meeting = None
        self.loaded_title = ""
        self.chips_all_for = None
        self._scanning = False
        self._again = False
        self._toast_id = 0
        self._ticks = 0
        self._news_seen = 0
        self._live_last = None
        self._dragging = False
        self._shown_playing = None
        self._sel_guard = False
        self.lit = None
        self.word_starts = []
        self.player = Player(lambda text: self.toast("Could not play the audio here: " + text))

        self.header = self.build_header()
        self.options = self.build_options()
        self.splitter = QSplitter(Qt.Horizontal)
        self.splitter.addWidget(self.build_sidebar())
        self.content = QWidget()
        self.stack = QStackedWidget()
        self.stack.addWidget(self.build_home())
        self.stack.addWidget(self.build_work())
        self.stack.addWidget(self.build_meeting())
        self.content.setLayout(vbox(self.stack))
        self.build_toast()
        self.splitter.addWidget(self.content)
        self.splitter.setStretchFactor(1, 1)
        self.splitter.setSizes([int(self.state.get("pane", 340)), 760])
        lay = vbox(self.header, spacing=0)
        lay.addWidget(self.splitter, 1)
        self.setLayout(lay)
        self.ticker = QTimer(self, timeout=self.tick)
        self.ticker.start(200)
        self.player_timer = QTimer(self, timeout=self.play_tick)
        self.player_timer.start(80)
        self.show_page("home")

    # -- construction -----------------------------------------------------
    def build_header(self):
        bar = QWidget()
        bar.setObjectName("header")
        self.record_btn = QPushButton("●  Record")
        self.record_btn.setObjectName("record")
        self.record_btn.setToolTip("Start recording (Ctrl+R)")
        self.record_btn.clicked.connect(self.toggle_record)
        menu = QMenu(self)
        for text, fn in (("Transcribe a file…", self.pick_file), ("Voices…", self.show_voices),
                         ("Names list…", self.show_names),
                         ("Suggest names in all meetings", self.suggest_all),
                         ("Tidy short bits in all meetings", self.tidy_all),
                         ("Open notes folder", self.open_notes), ("About", self.about)):
            menu.addAction(text, fn)
        more = QToolButton()
        more.setText("☰")
        more.setMenu(menu)
        more.setPopupMode(QToolButton.InstantPopup)
        more.setToolTip("Menu")
        title = label("Meeting Recorder")
        title.setStyleSheet("font-weight: bold; color: #1c252e;")
        bar.setLayout(hbox(self.record_btn, "stretch", title, "stretch", more, margins=(10, 8, 10, 8)))
        self.menu = menu
        return bar

    def build_options(self):
        box = QWidget()
        self.people = QSpinBox()
        self.people.setRange(0, 15)
        self.people.setSpecialValueText("Auto")
        self.people.setToolTip("Leave on Auto. If a meeting shows the wrong number of speakers, set the real "
                               "number and press Redo speakers.")
        self.online = QCheckBox("Online call (also record computer audio)")
        self.online.setToolTip("Tick for Teams, Zoom or Meet so the other side is recorded too. "
                               "Headphones avoid an echo.")
        self.mic = QComboBox()
        self.mic.setToolTip("Which microphone to record. Auto takes a USB mic if one is plugged in, else this "
                            "computer's own. You can switch while recording.")
        self.mic.setSizeAdjustPolicy(QComboBox.AdjustToMinimumContentsLengthWithIcon)
        self.mic.setMinimumContentsLength(30)
        self.mic.addItem("Microphone: Auto", None)
        self._mics_filled = False
        self.mic.activated.connect(self.on_mic_picked)
        self.mic_test_btn = QPushButton("Test")
        self.mic_test_btn.setToolTip("Record a few seconds from this microphone, see the level and hear it back")
        self.mic_test_btn.clicked.connect(self.toggle_mic_test)
        self.mic_row = QWidget()
        self.mic_row.setLayout(hbox(label("Mic"), self.mic, self.mic_test_btn))
        self.mic_meter = QProgressBar()
        self.mic_meter.setRange(0, 1000)
        self.mic_meter.setTextVisible(False)
        self.mic_meter.hide()
        self.mic_note = label("", "rowSub", wrap=True)
        self.mic_note.hide()
        self.mic_test = None
        self.mic_verdict_for = None
        self.test_player = None
        self.bt_in_use = {}  # Bluetooth card -> the music profile to give back when its mic is no longer used
        self.test_timer = QTimer(self, timeout=self.mic_test_tick)
        self.mic_refresh = QTimer(self, singleShot=True, timeout=self.fill_mics)
        from PySide6.QtMultimedia import QMediaDevices
        self.mic_devices = QMediaDevices(self)  # plugging in a USB mic or connecting headphones refreshes the list
        self.mic_devices.audioInputsChanged.connect(lambda: self.mic_refresh.start(700))
        self.mic_devices.audioOutputsChanged.connect(lambda: self.mic_refresh.start(700))
        self.people_row = QWidget()
        self.people_row.setLayout(hbox(label("People"), self.people, "stretch"))
        box.setLayout(vbox(self.people_row, self.online, self.mic_row, self.mic_meter, self.mic_note, spacing=6))
        QTimer.singleShot(0, self.restore_bluetooth_left_on)
        QTimer.singleShot(0, self.fill_mics)
        return box

    # -- microphones ------------------------------------------------------
    def fill_mics(self):
        """List the microphones there are now, keeping the choice (it comes back when its mic does)."""
        chosen = self.state.get("mic")
        mics = capture.microphones()
        names = dict(mics)
        auto = capture.best_microphone()
        in_use = {card.split(".", 1)[1] for card in self.bt_in_use}  # headsets switched on by this app
        self.mic.blockSignals(True)
        self.mic.clear()
        self.mic.addItem("Auto · " + (capture.mic_label(auto, names[auto]) if auto in names else "system default"),
                         None)
        for mid, name in mics:
            if mid.startswith("bluez_input.") and any(addr in mid for addr in in_use):
                continue  # listed below as the headset this app turned on
            self.mic.addItem(capture.mic_label(mid, name), mid)
        headsets = capture.bluetooth_headsets()
        listed = {card for card, _ in headsets}
        for card in self.bt_in_use:
            if card not in listed:
                headsets.append((card, self.state.get("bt_names", {}).get(card, "Bluetooth headset")))
        for card, name in headsets:
            self.mic.addItem(f"{name} mic (Bluetooth headset)", "bt:" + card)
            self.mic.setItemData(self.mic.count() - 1, "Turns on the headset's microphone while it records. "
                                 "The headphones sound like a phone call until it stops.", Qt.ToolTipRole)
            self.state.setdefault("bt_names", {})[card] = name
        index = self.mic.findData(chosen) if chosen else 0
        self.mic.setCurrentIndex(max(index, 0))
        self.mic.blockSignals(False)
        self._mics_filled = True
        self.update_mic_note()

    def update_mic_note(self):
        choice = self.mic.currentData()
        if self.mic_test or (self.mic_verdict_for is not None and self.mic_verdict_for == (choice or "auto")):
            return  # a test is running or its result is showing
        self.mic_note.setStyleSheet("")
        if choice and choice.startswith("bt:"):
            text = ("A headset mic mostly hears whoever wears it: good for calls, poor for a room. While it "
                    "records, the headphones sound like a phone call; music quality comes back when you stop.")
        elif choice is None and self.state.get("mic") and self.mic.findData(self.state["mic"]) < 0:
            text = "The microphone you picked last time is not connected, so Auto is used."
        else:
            text = ""
        self.mic_note.setText(text)
        self.mic_note.setVisible(bool(text))

    def on_mic_picked(self, index):
        choice = self.mic.itemData(index)
        self.state["mic"] = choice
        self.mic_verdict_for = None
        if self.mic_test:
            self.stop_mic_test()
        self.update_mic_note()
        if self.rec:
            mid, problem = self.resolve_mic(choice)
            if problem:
                self.toast(problem)
            self.rec.switch_mic(mid)
            QTimer.singleShot(3000, self.release_bluetooth)  # a headset that is no longer recording
        else:
            self.release_bluetooth()

    def resolve_mic(self, choice):
        """(microphone id to record, problem to tell or None). Turns on a Bluetooth headset's mic."""
        if choice and choice.startswith("bt:"):
            card = choice[3:]
            QApplication.setOverrideCursor(Qt.WaitCursor)
            try:
                mid, before = capture.headset_mic_on(card)
            except RuntimeError as exc:
                return capture.best_microphone(), f"Could not turn on the headset's microphone ({exc}), so Auto is used."
            finally:
                QApplication.restoreOverrideCursor()
            if card not in self.bt_in_use:
                self.bt_in_use[card] = before
                self.state["bt_restore"] = dict(self.bt_in_use)  # put back even if the app is killed
                save_state(self.state)
            return mid, None
        if choice and choice not in dict(capture.microphones()):
            return capture.best_microphone(), "That microphone is not connected, so Auto is used."
        return choice or capture.best_microphone(), None

    def release_bluetooth(self):
        """Give headsets their music quality back once nothing records from their mic."""
        for card, profile in list(self.bt_in_use.items()):
            address = card.split(".", 1)[1]
            if self.rec and address in (self.rec.mic_id or ""):
                continue
            if self.mic_test and not self.mic_test.done:
                continue
            if profile:
                capture.set_card_profile(card, profile)
            del self.bt_in_use[card]
        self.state["bt_restore"] = dict(self.bt_in_use)
        save_state(self.state)

    def restore_bluetooth_left_on(self):
        """The app closed while a headset's mic was on: give it its music profile back."""
        for card, profile in (self.state.pop("bt_restore", None) or {}).items():
            if profile and capture.card_profile(card) in capture.HEADSET_PROFILES:
                capture.set_card_profile(card, profile)

    def toggle_mic_test(self):
        if self.mic_test:
            self.stop_mic_test()
            return
        if self.test_player:
            self.test_player.stop()
        mid, problem = self.resolve_mic(self.mic.currentData())
        if problem:
            self.toast(problem)
        if not mid:
            self.mic_note.setText("No microphone found. Plug one in; the list updates by itself.")
            self.mic_note.show()
            return
        self.mic_verdict_for = None
        self.mic_test = capture.MicTest(mid, seconds=5)
        self.mic_test_name = capture.mic_label(mid, dict(capture.microphones()).get(mid, mid))
        self.mic_test_started = time.monotonic()
        self.mic_test_btn.setText("Stop test")
        self.mic_meter.setValue(0)
        self.mic_meter.show()
        self.mic_note.setStyleSheet("")
        self.mic_note.show()
        self.test_timer.start(50)

    def stop_mic_test(self):
        if self.mic_test:
            self.mic_test.stop()  # the tick sees it finish and tidies up

    def mic_test_tick(self):
        t = self.mic_test
        if t is None:
            self.test_timer.stop()
            return
        if not t.done:
            self.mic_meter.setValue(meter_value(t.level))
            left = max(0, int(t.seconds - (time.monotonic() - self.mic_test_started)) + 1)
            self.mic_note.setText(f"Listening to {self.mic_test_name}. Say a sentence in your normal voice… {left}")
            return
        self.test_timer.stop()
        self.mic_test = None
        self.mic_test_btn.setText("Test")
        self.mic_meter.hide()
        if t.error:
            self.show_mic_verdict(False, f"Could not record from this microphone: {t.error}")
        elif t.stopping:
            self.mic_note.hide()
        else:
            ok, verdict = capture.judge_level(t.audio)
            path = Path(tempfile.gettempdir()) / "meeting-recorder-mic-test.wav"
            try:
                engine.sf.write(path, t.audio, engine.RATE)
                if self.test_player is None:
                    self.test_player = Player(lambda text: self.toast("Could not play the test back: " + text))
                self.test_player.stop()
                self.test_player.load(path)
                self.test_player.play()
                verdict += " Playing it back now."
                QTimer.singleShot(int(len(t.audio) / engine.RATE * 1000) + 1500, self.release_bluetooth)
            except Exception as exc:
                verdict += f" (Could not play it back: {exc})"
                self.release_bluetooth()
            self.show_mic_verdict(ok, verdict)
            return
        self.release_bluetooth()

    def show_mic_verdict(self, ok, text):
        self.mic_verdict_for = self.mic.currentData() or "auto"
        self.mic_note.setText(("✓ " if ok else "⚠ ") + text)
        self.mic_note.setStyleSheet(f"color: {'#0A6F64' if ok else '#9A4A00'};")
        self.mic_note.show()

    def build_sidebar(self):
        side = QWidget()
        side.setObjectName("sidebar")
        side.setMinimumWidth(260)
        self.search = QLineEdit()
        self.search.setPlaceholderText("Search meetings (Ctrl+F)")
        self.search.setClearButtonEnabled(True)
        self.search.textChanged.connect(self.on_search)
        self.list = QListWidget()
        self.list.setObjectName("meetings")
        self.list.setSelectionMode(QAbstractItemView.SingleSelection)
        self.list.setVerticalScrollMode(QAbstractItemView.ScrollPerPixel)
        self.list.currentItemChanged.connect(self.on_row_selected)
        self.empty_lib = self.hint_box("No meetings yet", "Press Record when your next meeting starts. "
                                                         "It will show up here.")
        self.no_match = self.hint_box("No matches", "Try a different word, a person's name or a date.")
        self.side_stack = QStackedWidget()
        for w in (self.list, self.empty_lib, self.no_match):
            self.side_stack.addWidget(w)
        side.setLayout(vbox(self.search, self.side_stack, spacing=0))
        return side

    def hint_box(self, title, text):
        box = QWidget()
        head = label(f"<b>{esc(title)}</b>", "rowTitle", wrap=True, center=True)
        body = label(text, "hint", wrap=True, center=True)
        box.setLayout(vbox("stretch", head, body, "stretch", margins=(24, 24, 24, 24)))
        box.head = head
        return box

    def build_home(self):
        page = QWidget()
        mic = QLabel()
        icon = QIcon.fromTheme("audio-input-microphone")
        if not icon.isNull():
            mic.setPixmap(icon.pixmap(64, 64))
            mic.setAlignment(Qt.AlignHCenter)
        hint = label("Press Record (Ctrl+R) when the meeting starts. Everything stays on this computer. "
                     "Pick a past meeting on the left to read it.", "hint", wrap=True, center=True)
        self.home_opts = QWidget()
        self.home_opts.setLayout(vbox())
        opts_row = QWidget()
        opts_row.setLayout(hbox("stretch", self.home_opts, "stretch"))
        tip = label(TIPS, "rowSub", wrap=True, center=True)
        inner = QWidget()  # a centred column; wrapped labels need a width, not an alignment, to size right
        inner.setMaximumWidth(560)
        col = vbox(mic, label("Ready when you are", "hintTitle", center=True), hint, opts_row, spacing=12)
        col.addSpacing(18)
        col.addWidget(tip)
        inner.setLayout(col)
        outer = vbox("stretch")
        outer.addLayout(hbox("stretch", inner, "stretch"))
        outer.addStretch(1)
        page.setLayout(outer)
        return page

    def build_work(self):
        page = QWidget()
        self.work_title = label("Recording", "hintTitle")
        # live recording
        self.live_box = QWidget()
        self.timer = label("0:00", "bigTimer")
        self.rec_dot = label("● REC", "recDot")
        self.pause_btn = QPushButton("Pause")
        self.pause_btn.setCheckable(True)
        self.pause_btn.toggled.connect(self.on_pause)
        self.meter = QProgressBar()
        self.meter.setRange(0, 1000)
        self.meter.setTextVisible(False)
        self.work_status = label("", "meta", wrap=True)
        self.work_opts = QWidget()
        self.work_opts.setLayout(hbox())
        self.preview_view = QTextEdit()
        self.preview_view.setReadOnly(True)
        self.preview_view.setObjectName("transcript")
        self.stop_btn = QPushButton("■  Stop and transcribe")
        self.stop_btn.setObjectName("record")
        self.stop_btn.clicked.connect(self.stop_recording)
        live = vbox(spacing=10)
        live.addLayout(hbox(self.timer, self.rec_dot, "stretch", self.pause_btn, spacing=14))
        for w in (self.meter, self.work_status, self.work_opts,
                  label("Rough live preview. A name appears when a voice clearly matches someone you have named "
                        "before; lines without one are not sure yet. The final transcript sorts out everyone.",
                        "rowSub", wrap=True)):
            live.addWidget(w)
        live.addWidget(self.preview_view, 1)
        live.addWidget(self.stop_btn)
        self.live_box.setLayout(live)
        # transcription progress
        self.prog_box = QWidget()
        self.prog_stage = label("Starting…", "hint", wrap=True)
        self.prog_bar = QProgressBar()
        self.prog_bar.setRange(0, 1000)
        self.prog_bar.setTextVisible(False)
        self.prog_box.setLayout(vbox("stretch", self.prog_stage, self.prog_bar, label(
            "The audio is saved. You can open other meetings or start a new recording while this finishes. "
            "The meeting opens here when it is ready.", "rowSub", wrap=True), "stretch", spacing=12))
        lay = vbox(self.work_title, spacing=10, margins=(24, 24, 24, 24))
        lay.addWidget(self.live_box, 1)
        lay.addWidget(self.prog_box, 1)
        page.setLayout(lay)
        return page

    def build_meeting(self):
        page = QWidget()
        self.title_entry = QLineEdit()
        self.title_entry.setObjectName("meetingTitle")
        self.title_entry.setPlaceholderText("Meeting title")
        self.title_entry.returnPressed.connect(lambda: (self.commit_title(), self.text_view.setFocus()))
        self.title_entry.editingFinished.connect(self.commit_title)
        self.meta = label("", "meta")
        self.chips = QWidget()
        self.chips_layout = FlowLayout()
        self.chips.setLayout(self.chips_layout)
        head = QWidget()
        head.setLayout(vbox(self.title_entry, self.meta, self.chips, spacing=4, margins=(22, 14, 22, 8)))

        bar = QWidget()
        bar.setObjectName("actionBar")
        self.btn_copy = QPushButton("Copy")
        self.btn_copy.setToolTip("Copy the transcript (Ctrl+C)")
        self.btn_copy.clicked.connect(self.copy_transcript)
        self.btn_speakers = QPushButton("Redo speakers")
        self.btn_speakers.setToolTip(
            "Sort out who said what again, using the People number beside this button (Auto lets the app "
            "guess). About a minute per hour of meeting. The words and typed names are kept.")
        self.btn_speakers.clicked.connect(lambda: self.redo_speakers(self.current))
        self.btn_second = QPushButton("Add 2nd recording…")
        self.btn_second.setToolTip(
            "Had a second device recording the same meeting (a phone at the other end of the table)? Add its "
            "recording and the transcript is rewritten from both: each part from the device that heard it best, "
            "and speakers told apart with both. Typed names are kept; a copy of the current transcript is kept.")
        self.btn_second.clicked.connect(lambda: self.add_second_recording(self.current))
        self.meet_opts = QWidget()
        self.meet_opts.setLayout(hbox())
        self.btn_folder = QPushButton("Open folder")
        self.btn_folder.clicked.connect(lambda: portable.open_path(self.current))
        self.btn_delete = QPushButton("Delete")
        self.btn_delete.setObjectName("danger")
        self.btn_delete.clicked.connect(self.delete_meeting)
        bar.setLayout(hbox(self.btn_copy, self.meet_opts, self.btn_speakers, self.btn_second,
                           self.btn_folder,
                           "stretch", self.btn_delete, margins=(12, 6, 12, 6)))

        self.job_strip = QWidget()
        self.job_strip.setObjectName("jobStrip")
        self.job_label = label("", "meta")
        self.job_bar = QProgressBar()
        self.job_bar.setRange(0, 1000)
        self.job_bar.setTextVisible(False)
        self.job_strip.setLayout(hbox(self.job_label, margins=(14, 8, 14, 8)))
        self.job_strip.layout().addWidget(self.job_bar, 1)
        self.job_strip.hide()

        self.err_box = QFrame()
        self.err_box.setObjectName("errBox")
        self.err_title = label("", "rowTitle", wrap=True)
        self.err_text = label("", "rowSub", wrap=True, selectable=True)
        retry = QPushButton("Try again")
        retry.clicked.connect(self.retry)
        self.err_box.setLayout(vbox(self.err_title, self.err_text, spacing=6, margins=(12, 10, 12, 10)))
        self.err_box.layout().addWidget(retry, 0, Qt.AlignLeft)
        self.err_box.hide()

        self.text_view = TranscriptView(self)
        self.unfinished = QWidget()
        warn = QFrame()
        warn.setObjectName("warnBox")
        self.fin_opts = QWidget()
        self.fin_opts.setLayout(hbox())
        self.btn_finish = QPushButton("Finish transcript")
        self.btn_finish.setObjectName("finish")
        self.btn_finish.clicked.connect(lambda: self.start_job(
            Job("finish", [str(self.current)], self.current, "Writing the transcript")))
        warn.setLayout(vbox(label("This recording has no transcript yet", "rowTitle"), label(
            "The audio is safe on this computer. The recording or the transcription was interrupted. "
            "Finish it to get the transcript.", "hint", wrap=True), self.fin_opts, spacing=8,
            margins=(16, 14, 16, 14)))
        warn.layout().addWidget(self.btn_finish, 0, Qt.AlignLeft)
        self.unfinished.setLayout(vbox(warn, "stretch", margins=(22, 22, 22, 22)))
        self.mid = QStackedWidget()
        self.mid.addWidget(self.text_view)
        self.mid.addWidget(self.unfinished)

        self.player_bar = QWidget()
        self.player_bar.setObjectName("player")
        self.play_btn = QPushButton("▶")
        self.play_btn.setFixedWidth(40)
        self.play_btn.clicked.connect(self.toggle_play)
        self.seek = QSlider(Qt.Horizontal)
        self.seek.setRange(0, 1000)
        self.seek.sliderPressed.connect(lambda: setattr(self, "_dragging", True))
        self.seek.sliderReleased.connect(self.on_seek_released)
        self.seek.actionTriggered.connect(self.on_seek_action)
        self.pos_label = label("0:00 / 0:00", "meta")
        self.player_bar.setLayout(hbox(self.play_btn, margins=(12, 6, 12, 6), spacing=10))
        self.player_bar.layout().addWidget(self.seek, 1)
        self.player_bar.layout().addWidget(self.pos_label)

        lay = vbox(head, bar, self.job_strip, self.err_box, spacing=0)
        lay.addWidget(self.mid, 1)
        lay.addWidget(self.player_bar)
        page.setLayout(lay)
        return page

    def build_toast(self):
        self.toast_box = QFrame(self.content)
        self.toast_box.setObjectName("toast")
        self.toast_label = label("", wrap=True)
        self.toast_label.setMaximumWidth(520)
        self.toast_action = QPushButton()
        self.toast_action.clicked.connect(lambda: self._toast_cb and self._toast_cb())
        close = QPushButton("✕")
        close.clicked.connect(self.toast_box.hide)
        self.toast_box.setLayout(hbox(self.toast_label, self.toast_action, close, spacing=10,
                                      margins=(14, 10, 14, 10)))
        self.toast_box.hide()
        self._toast_cb = None
        self.content.installEventFilter(self)

    def resizeEvent(self, ev):
        super().resizeEvent(ev)
        self.place_toast()

    def place_toast(self):
        if self.toast_box.isVisible():
            self.toast_box.adjustSize()
            r = self.content.rect()
            self.toast_box.move(r.center().x() - self.toast_box.width() // 2, r.bottom() - self.toast_box.height() - 14)
            self.toast_box.raise_()

    # -- pages ------------------------------------------------------------
    def show_page(self, page):
        self.page = page
        if page != "meeting":
            self.player.stop()
        self.stack.setCurrentIndex({"home": 0, "work": 1, "meeting": 2}[page])
        if page == "home":
            self.home_opts.layout().addWidget(self.options)
            self.online.setEnabled(True)
            self.mic.setEnabled(True)
            self.mic_test_btn.show()
            self.mic.show()
            self.online.show()
        elif page == "work":
            self.work_opts.layout().addWidget(self.options)
            idle = self.rec is None and self.demo is None
            self.online.setEnabled(idle)
            self.mic.setEnabled(idle or self.rec is not None)  # switching mic mid-meeting is fine
            self.mic_test_btn.setVisible(idle)
            if not idle and self.mic_test:
                self.stop_mic_test()
        self.update_header()

    def update_header(self):
        on = bool(self.rec or self.demo)
        self.record_btn.setText("■  Stop" if on else "●  Record")
        self.record_btn.setToolTip("Stop and transcribe (Ctrl+R)" if on else "Start recording (Ctrl+R)")
        self.record_btn.setProperty("recording", "true" if on else "false")
        self.record_btn.style().unpolish(self.record_btn)
        self.record_btn.style().polish(self.record_btn)

    def toast(self, text, action=None, cb=None, seconds=8):
        self.toast_label.setText(text)
        self._toast_cb = cb
        self.toast_action.setVisible(bool(action))
        if action:
            self.toast_action.setText(action)
        self.toast_box.show()
        self.place_toast()
        self._toast_id += 1
        mine = self._toast_id
        if seconds:
            QTimer.singleShot(seconds * 1000, lambda: mine == self._toast_id and self.toast_box.hide())

    # -- library list -----------------------------------------------------
    def refresh(self, sync=False):
        if self._scanning:
            self._again = True
            return
        extra = set()
        if self.rec:
            extra.add(self.rec.folder.name)
        for j in (self.job, *self.queue):
            if j and j.folder:
                extra.add(j.folder.name)

        def work():
            ms = self.lib.scan(extra)
            if sync:
                self.apply_scan(ms)
            else:
                post(lambda: self.apply_scan(ms))

        self._scanning = True
        if sync:
            work()
        else:
            threading.Thread(target=work, daemon=True).start()

    def status_of(self, m):
        if self.rec and m.folder == self.rec.folder:
            return "Recording…", "rec"
        if self.demo and m.folder == self.demo:
            return "Recording…", "rec"
        if self.job and self.job.folder == m.folder:
            verb = "Relabelling" if self.job.kind == "speakers" else "Transcribing"
            return f"{verb} {int(self.job.frac * 100)}%", "busy"
        if any(j.folder == m.folder for j in self.queue):
            return "Queued", "wait"
        elsewhere = portable.working_on(m.folder)  # another app or computer is writing it
        if elsewhere:
            return ("Relabelling…" if elsewhere == "speakers" else "Transcribing…"), "busy"
        if not m.ready:
            return "Unfinished", "warn"
        return "Ready", "ok"

    def apply_scan(self, meetings):
        self._scanning = False
        if self.job and self.job.kind == "import" and self.job.folder is None:
            fresh = [m for m in meetings if m.name not in self.job.snapshot]
            if fresh:
                self.job.folder = fresh[0].folder
        seen = set()
        for m in meetings:
            seen.add(m.folder)
            info = self.rows.get(m.folder)
            if info is None:
                info = self.rows[m.folder] = RowInfo(m)
            info.m = m
            info.status, info.cls = self.status_of(m)
            info.secs = self.rec.samples / engine.RATE if self.rec and m.folder == self.rec.folder else None
        for folder in [f for f in self.rows if f not in seen]:
            self.rows.pop(folder)
        self.rebuild_list()
        cur = self.rows.get(self.current) if self.current else None
        if cur and self.page == "meeting" and cur.m.ready and self.cur_data is None:
            self.load_meeting(self.current)  # finished elsewhere
        if self._again:
            self._again = False
            self.refresh()

    def rebuild_list(self):
        """Newest first, under Today / This week / Earlier, only rows matching the search."""
        self._sel_guard = True
        scroll = self.list.verticalScrollBar().value()
        self.list.clear()  # deletes the old row widgets; fresh ones are made below
        self.row_widgets = {}
        group = None
        for info in sorted(self.rows.values(), key=lambda r: r.m.started, reverse=True):
            if self.query:
                ok, snippet = self.index.match(info.m, self.query)
                info.matched, info.snippet = ok, snippet if ok else ""
                if not ok:
                    continue
            else:
                info.matched, info.snippet = True, ""
            row = MeetingRow(info.m)
            row.update_row(info.m, info.status, info.cls, info.secs)
            row.set_snippet(info.snippet)
            self.row_widgets[info.m.folder] = row
            g = group_of(info.m.started)
            if g != group:
                group = g
                head = QListWidgetItem()
                head.setFlags(Qt.NoItemFlags)
                lbl = label(g[1].upper(), "groupHeader")
                head.setSizeHint(lbl.sizeHint())
                self.list.addItem(head)
                self.list.setItemWidget(head, lbl)
            item = QListWidgetItem()
            item.setData(Qt.UserRole, str(row.m.folder))
            item.setSizeHint(row.sizeHint())
            self.list.addItem(item)
            self.list.setItemWidget(item, row)
            if row.m.folder == self.current and self.page == "meeting":
                self.list.setCurrentItem(item)
        self.list.verticalScrollBar().setValue(scroll)
        self._sel_guard = False
        self.update_empty()

    def visible_rows(self):
        out = []
        for i in range(self.list.count()):
            folder = self.list.item(i).data(Qt.UserRole)
            if folder:
                out.append(self.rows[Path(folder)])
        return out

    def on_search(self, text):
        self.query = text.strip()
        self.rebuild_list()

    def update_empty(self):
        if not self.rows:
            self.side_stack.setCurrentWidget(self.empty_lib)
        elif self.query and not any(r.matched for r in self.rows.values()):
            self.no_match.head.setText(f"<b>No matches for “{esc(self.query)}”</b>")
            self.side_stack.setCurrentWidget(self.no_match)
        else:
            self.side_stack.setCurrentWidget(self.list)

    def select_folder(self, folder):
        for i in range(self.list.count()):
            if self.list.item(i).data(Qt.UserRole) == str(folder):
                self.list.setCurrentRow(i)
                return

    def on_row_selected(self, item, _old=None):
        if item is None or self._sel_guard or not item.data(Qt.UserRole):
            return
        folder = Path(item.data(Qt.UserRole))
        if self.rec and folder == self.rec.folder or self.demo and folder == self.demo:
            self.show_page("work")
            return
        if self.job and self.job.kind in ("record", "import") and self.job.folder == folder \
                and self.work_job is self.job:
            self.show_page("work")
            return
        self.load_meeting(folder)

    # -- meeting view -----------------------------------------------------
    def load_meeting(self, folder):
        self.player.stop()
        self.current = folder
        m = self.rows[folder].m if folder in self.rows else self.lib._meeting(folder, True)
        self.cur_meeting = m
        self.cur_data = None
        busy = self.job is not None and self.job.folder == folder
        if m.ready:
            try:
                self.cur_data = read_data(folder)
            except (OSError, ValueError):
                self.cur_data = None
        ready = self.cur_data is not None
        self.title_entry.setText(m.title)
        self.title_entry.setEnabled(ready and not busy)
        self.loaded_title = m.title
        self.meta.setText(self.meta_line(m))
        self.fill_chips()
        self.fill_transcript()
        self.mid.setCurrentWidget(self.text_view if ready else self.unfinished)
        (self.meet_opts if ready else self.fin_opts).layout().addWidget(self.people_row)
        self.update_actions()
        self.show_error(folder)
        self.show_job_strip()
        self.player_bar.setVisible(m.has_audio and ready)
        if m.has_audio:
            self.seek.setRange(0, int(max(1.0, m.seconds or 1) * 10))
            self.seek.setValue(0)
            self.update_position(0)
            self.set_play_icon(False)
        self.show_page("meeting")
        self.select_folder(folder)

    def meta_line(self, m):
        parts = [f"{portable.long_date(m.started)}, {portable.hour12(m.started)}"]
        if m.seconds is not None:
            parts.append(clock(m.seconds))
        if m.ready and m.speakers is not None:
            parts.append(people_text(m.speakers, m.brief))
        elif not m.ready:
            parts.append("Unfinished")
        return "  ·  ".join(parts)

    def update_actions(self):
        ready = self.cur_data is not None
        busy = self.job is not None and self.job.folder == self.current
        recording = self.rec is not None
        for b in (self.btn_copy, self.meet_opts, self.btn_speakers, self.btn_second):
            b.setVisible(ready)
        self.btn_speakers.setEnabled(bool(ready and not busy and not recording and self.cur_meeting.has_audio))
        self.btn_second.setEnabled(self.btn_speakers.isEnabled())
        self.btn_finish.setEnabled(not busy and not recording and self.current not in [j.folder for j in self.queue])
        self.btn_delete.setEnabled(not busy)

    def fill_chips(self):
        while self.chips_layout.count():
            w = self.chips_layout.takeAt(0).widget()
            if w:
                w.deleteLater()
        data = self.cur_data
        if not data:
            return
        order, who = display_names(data)
        talk = {}
        for t in data["turns"]:
            talk[t["spk"]] = talk.get(t["spk"], 0) + (t["end"] - t["start"])
        everyone = self.chips_all_for == self.current
        keep = sorted(range(len(order)), key=lambda i: -talk.get(order[i], 0))[:None if everyone else 8]
        for i in sorted(keep):
            color = SPEAKER_COLORS[i % len(SPEAKER_COLORS)]
            score = data.get("guessed", {}).get(str(order[i]))
            intro = data.get("introduced", {}).get(str(order[i])) if score is not None else None
            mark = " <span style='color:#5f6b75'>?</span>" if score is not None else ""
            brief = is_brief(data, order[i], talk)
            shown = f"{esc(who[i])} <span style='color:#5f6b75'>({talk.get(order[i], 0):.0f} s)</span>" if brief else esc(who[i])
            btn = colored_button(f"<span style='color:{color}'>●</span> {shown}{mark}", "chip")
            if intro:
                tip = (f"Introduced themselves at {clock(intro['t'])}: \u201c{intro['quote']}\u201d "
                       "Click to confirm or correct.")
            elif score is not None:
                tip = f"Recognised by voice ({score:.0%} match). Click to confirm or correct."
            elif brief:
                tip = ("A brief voice: under 30 seconds of speech, often a cough or a scrap of someone else. "
                       "Click to give it a name, or Redo speakers with the real People count.")
            else:
                tip = "Click to rename this speaker"
            btn.setToolTip(tip)
            btn.clicked.connect(lambda _c=False, b=btn, s=order[i], k=i: self.rename_popup(b, s, k))
            self.chips_layout.addWidget(btn)
        if len(order) > len(keep):
            more = QPushButton(f"+ {len(order) - len(keep)} quieter voices")
            more.setObjectName("flat")
            more.setToolTip("Show every speaker so you can name them")

            def show_all():
                self.chips_all_for = self.current
                self.fill_chips()

            more.clicked.connect(show_all)
            self.chips_layout.addWidget(more)
        self.chips.updateGeometry()

    def rename_popup(self, btn, spk, index):
        pop = Popup(self)
        entry = QLineEdit(self.cur_data["names"].get(str(spk), ""))
        entry.setPlaceholderText(f"Speaker {index + 1}")
        entry.setMinimumWidth(220)
        entry.setCompleter(name_completer(entry))  # the same spelling every time keeps one person one person
        guessed = str(spk) in self.cur_data.get("guessed", {})
        save = QPushButton("Confirm" if guessed else "Rename")
        save.setDefault(True)
        if guessed:
            entry.textChanged.connect(lambda t: save.setText(
                "Confirm" if t.strip() == self.cur_data["names"].get(str(spk)) else "Rename"))

        def commit():
            pop.close()
            self.rename_speaker(spk, entry.text().strip())

        entry.returnPressed.connect(commit)
        save.clicked.connect(commit)
        pop.lay.addLayout(hbox(entry, save, spacing=6))
        longest = sorted(((t["end"] - t["start"], t["start"], t["text"]) for t in self.cur_data.get("turns", [])
                          if t["spk"] == spk), reverse=True)[:3]
        if longest:  # the longest passages are the easiest way to tell who a voice is
            pop.lay.addWidget(label("Their longest passages: listen to tell who it is.", "meta"))
            for secs, start, text in longest:
                words = text.split(" ")
                b = QPushButton(f"▶ {secs:.0f} s at {clock(start)}: {' '.join(words[:10])}{'…' if len(words) > 10 else ''}")
                b.setObjectName("flat")
                b.clicked.connect(lambda _c=False, t0=start: self.play_from(t0))
                pop.lay.addWidget(b)
        pop.show_at(btn.mapToGlobal(QPoint(0, btn.height() + 2)))
        entry.setFocus()
        entry.selectAll()
        self._popup = pop

    def rename_speaker(self, spk, name):
        folder = self.current
        if self.job and self.job.folder == folder:
            self.toast("Wait for the transcription to finish before renaming.")
            return
        try:
            data = read_data(folder)
            names = data.setdefault("names", {})
            if name:
                names[str(spk)] = name
            else:
                names.pop(str(spk), None)
            data.setdefault("guessed", {}).pop(str(spk), None)  # typed or confirmed: yours now
            data.setdefault("introduced", {}).pop(str(spk), None)
            write_data(folder, data)
            engine.render(folder)
        except (OSError, ValueError, KeyError) as exc:
            self.toast(f"Could not save the name: {exc}")
            return
        self.learn_voices(folder)
        self.cur_data = data
        self.fill_chips()
        self.fill_transcript(keep_scroll=True)
        self.refresh()

    def commit_title(self):
        folder, data = self.current, self.cur_data
        if not data or self.job and self.job.folder == folder:
            return False
        new = self.title_entry.text().strip()
        if new == self.loaded_title:
            return False
        try:
            data = read_data(folder)
            if new:
                data["title"] = new
            else:
                data.pop("title", None)
            write_data(folder, data)
            engine.render(folder)
        except (OSError, ValueError) as exc:
            self.toast(f"Could not save the title: {exc}")
            return False
        self.cur_data = data
        self.loaded_title = new or default_title(folder, parse_started(folder))
        if not new:
            self.title_entry.setText(self.loaded_title)
        self.refresh()
        return False

    def fill_transcript(self, keep_scroll=False):
        view = self.text_view
        bar = view.verticalScrollBar()
        pos = bar.value()
        view.clear()
        view.heads, view.word_pos = [], []
        self.lit = None
        view.setExtraSelections([])
        data = self.cur_data
        if not data:
            return
        order, who = display_names(data)
        idx = {s: i for i, s in enumerate(order)}
        turns = data.get("turns", [])
        words = data.get("words") or []
        ranges = engine.turn_words(words) if words else []
        marks = [] if len(ranges) == len(turns) else None
        cur = QTextCursor(view.document())
        plain = QTextCharFormat()
        plain.setForeground(QColor("#1c252e"))
        time_fmt = QTextCharFormat()
        time_fmt.setForeground(QColor("#5d6b76"))
        time_fmt.setFontPointSize(10)
        aside_fmt = QTextCharFormat()
        aside_fmt.setForeground(QColor("#6b7781"))
        aside_fmt.setFontItalic(True)
        if not turns:
            cur.insertText("No speech was recognised. Play the audio to check the microphone.", plain)
        for k, (t, how) in enumerate(zip(turns, tidy.layout(turns))):
            i = idx[t["spk"]]
            if how != "new":
                # A short reply sits inside the passage it answers, and the same person carrying on
                # after it stays in that paragraph (tidy.py). Clicking the reply's name fixes it.
                if how == "aside":
                    cur.insertText("  [", aside_fmt)
                    name_fmt = QTextCharFormat(aside_fmt)
                    name_fmt.setForeground(QColor(SPEAKER_COLORS[i % len(SPEAKER_COLORS)]))
                    ns = cur.position()
                    cur.insertText(who[i], name_fmt)
                    ne = cur.position()
                    cur.insertText(": ", aside_fmt)
                    view.heads.append((ns, ne, ne, ne))
                else:
                    cur.insertText(" ", plain)
                    view.heads.append((cur.position(),) * 4)
                fmt = aside_fmt if how == "aside" else plain
                start = cur.position()
                cur.insertText(t["text"], fmt)
                if how == "aside":
                    cur.insertText("]", aside_fmt)
                if marks is not None:
                    a, b = ranges[k]
                    if " ".join(w["w"] for w in words[a:b + 1]) != t["text"]:
                        marks = None
                        continue
                    for w in words[a:b + 1]:
                        marks.append((start, start + len(w["w"])))
                        start += len(w["w"]) + 1
                continue
            block = cur.blockFormat()
            block.setTopMargin(16 if k else 0)
            block.setBottomMargin(2)
            if k:
                cur.insertBlock(block)
            else:
                cur.setBlockFormat(block)
            name_fmt = QTextCharFormat()
            name_fmt.setForeground(QColor(SPEAKER_COLORS[i % len(SPEAKER_COLORS)]))
            name_fmt.setFontWeight(QFont.Bold)
            ns = cur.position()
            cur.insertText(who[i], name_fmt)
            ne = cur.position()
            cur.insertText("   ", plain)
            ts = cur.position()
            cur.insertText(f"▶ {clock(t['start'])}", time_fmt)
            view.heads.append((ns, ne, ts, cur.position()))
            text_block = cur.blockFormat()
            text_block.setTopMargin(0)
            text_block.setBottomMargin(0)
            cur.insertBlock(text_block)
            start = cur.position()
            cur.insertText(t["text"], plain)
            if marks is not None:
                a, b = ranges[k]
                if " ".join(w["w"] for w in words[a:b + 1]) != t["text"]:
                    marks = None  # stored turns differ from the words: no word highlighting
                    continue
                for w in words[a:b + 1]:
                    marks.append((start, start + len(w["w"])))
                    start += len(w["w"]) + 1
        view.word_pos = marks or []
        self.word_starts = [w["t"] for w in words] if marks else []
        QTimer.singleShot(0, lambda: bar.setValue(pos if keep_scroll else 0))

    def on_transcript_click(self, part, global_pos):
        kind, k = part
        if kind == "time":
            self.play_from(self.cur_data["turns"][k]["start"])
        elif kind == "word":
            self.play_from(max(0.0, self.cur_data["words"][k]["t"] - 0.15))
        elif kind == "name" and self.can_fix_speakers():
            first, last = engine.turn_words(self.cur_data["words"])[k]
            self.speaker_picker(global_pos, first, last, "this passage")

    # -- fixing who said what -------------------------------------------------
    def can_fix_speakers(self):
        if self.job and self.job.folder == self.current:
            self.toast("Wait for the transcription to finish before changing speakers.")
            return False
        if not self.cur_data or not self.cur_data.get("words"):
            self.toast("This transcript is too old to change speakers by passage. Press Redo speakers first.")
            return False
        return True

    def selected_words(self):
        """(first, last) word indexes covered by the text selection, or None."""
        cur = self.text_view.textCursor()
        marks = self.text_view.word_pos
        if not cur.hasSelection() or not marks:
            return None
        a, b = cur.selectionStart(), cur.selectionEnd()
        ends = [m[1] for m in marks]
        first = bisect.bisect_right(ends, a)  # first word ending after the selection starts
        last = bisect.bisect_left([m[0] for m in marks], b) - 1  # last word starting before it ends
        if first >= len(marks) or last < first:
            return None
        return first, last

    def pick_speaker_for_selection(self, span, global_pos):
        if self.can_fix_speakers():
            n = span[1] - span[0] + 1
            self.speaker_picker(global_pos, span[0], span[1], f"these {n} words")

    def speaker_picker(self, global_pos, first, last, what):
        """Give words first..last to someone already in the meeting or a new name."""
        data = self.cur_data
        order, who = display_names(data)
        words = data["words"]
        now = {w["spk"] for w in words[first:last + 1]}
        pop = Popup(self)
        pop.lay.addWidget(label(f"Who said {what}?", "meta"))
        near = []  # most fixes give a trailing or leading bit to the person talking just before or after
        for where, j in (("Same as before", first - 1), ("Same as after", last + 1)):
            if 0 <= j < len(words) and {words[j]["spk"]} != now and words[j]["spk"] not in [s for s, _ in near]:
                near.append((words[j]["spk"], where))

        def give(s):
            pop.close()
            self.move_words(first, last, spk=s)

        for s, where in near:
            i = order.index(s)
            color = SPEAKER_COLORS[i % len(SPEAKER_COLORS)]
            b = colored_button(f"{where}: <span style='color:{color}'>●</span> <b>{esc(who[i])}</b>", "chip")
            b.clicked.connect(lambda _c=False, s=s: give(s))
            pop.lay.addWidget(b)
        if near:
            line = QFrame()
            line.setFrameShape(QFrame.HLine)
            line.setStyleSheet("color: #d9dde1;")
            pop.lay.addWidget(line)
        for i, s in enumerate(order):
            if now == {s} or s in [n for n, _ in near]:
                continue
            color = SPEAKER_COLORS[i % len(SPEAKER_COLORS)]
            b = colored_button(f"<span style='color:{color}'>●</span> {esc(who[i])}")
            b.clicked.connect(lambda _c=False, s=s: give(s))
            pop.lay.addWidget(b)
        entry = QLineEdit()
        entry.setPlaceholderText("Someone else…")
        entry.setCompleter(name_completer(entry))
        go = QPushButton("Move")

        def to_name():
            name = entry.text().strip()
            if name:
                pop.close()
                self.move_words(first, last, name=name)

        entry.returnPressed.connect(to_name)
        go.clicked.connect(to_name)
        pop.lay.addLayout(hbox(entry, go, spacing=6))
        pop.show_at(global_pos)
        self._popup = pop

    def move_words(self, first, last, spk=None, name=None):
        folder = self.current
        try:
            data = read_data(folder)
            engine.reassign(data, first, last, spk=spk, name=name)
            write_data(folder, data)
            engine.render(folder)
        except (OSError, ValueError, KeyError, IndexError) as exc:
            self.toast(f"Could not change the speaker: {exc}")
            return
        self.cur_data = data
        self.learn_voices(folder)  # fixed passages make the voice prints cleaner too
        self.fill_chips()
        self.fill_transcript(keep_scroll=True)
        self.refresh()

    # -- playback ---------------------------------------------------------
    def play_tick(self):
        """While a meeting is open: move the seek bar with the audio and light up the word being said."""
        if not self.player.pipe or self.page != "meeting":
            return
        pos = self.player.position()
        playing = self.player.playing()
        if self._shown_playing != playing:
            self._shown_playing = playing
            self.set_play_icon(playing)  # also after the audio reaches the end
        if pos is None:
            return
        if not self._dragging:
            self.seek.setValue(int(pos * 10))
        self.update_position(pos)
        self.light_word(pos)

    def light_word(self, pos):
        view = self.text_view
        if not view.word_pos:
            return
        words = self.cur_data["words"]
        i = bisect.bisect_right(self.word_starts, pos) - 1
        if i >= 0 and pos > words[i]["end"] + 1.5:
            i = -1  # a pause: nothing is being said
        if i == self.lit:
            return
        was_visible = self.lit is None or self.lit < 0 or self.on_screen(view.word_pos[self.lit][0])
        self.lit = i
        if i < 0:
            view.setExtraSelections([])
            return
        a, b = view.word_pos[i]
        sel = QTextEdit.ExtraSelection()
        cur = QTextCursor(view.document())
        cur.setPosition(a)
        cur.setPosition(b, QTextCursor.KeepAnchor)
        sel.cursor = cur
        fmt = QTextCharFormat()
        fmt.setBackground(QColor("#cdeee9"))  # the word being played (teal tint)
        sel.format = fmt
        view.setExtraSelections([sel])
        if was_visible and not self.on_screen(a):  # follow along, unless you scrolled away to read
            rect = view.cursorRect(cur)
            bar = view.verticalScrollBar()
            bar.setValue(bar.value() + rect.top() - int(view.viewport().height() * 0.3))

    def on_screen(self, position):
        cur = QTextCursor(self.text_view.document())
        cur.setPosition(position)
        rect = self.text_view.cursorRect(cur)
        return 0 <= rect.top() and rect.bottom() <= self.text_view.viewport().height()

    def audio_path(self):
        flac = self.current / "audio.flac"
        wav = self.current / "audio.wav"  # recorded by the Flutter or iPad app
        return wav if not flac.exists() and wav.exists() else flac

    def play_from(self, seconds):
        path = self.audio_path()
        if not path.exists():
            self.toast("This meeting has no audio file to play.")
            return
        self.player.load(path)
        self.player.seek(seconds)
        self.player.play()
        self.set_play_icon(True)

    def toggle_play(self):
        if not self.player.pipe:
            self.play_from(self.seek.value() / 10)
            return
        if self.player.playing():
            self.player.pause()
            self.set_play_icon(False)
        else:
            self.player.play()
            self.set_play_icon(True)

    def set_play_icon(self, playing):
        self.play_btn.setText("❚❚" if playing else "▶")

    def on_seek_action(self, _action):
        if not self._dragging:  # a click on the bar or the arrow keys
            QTimer.singleShot(0, lambda: self.seek_to(self.seek.value() / 10))

    def on_seek_released(self):
        self._dragging = False
        self.seek_to(self.seek.value() / 10)

    def seek_to(self, seconds):
        self.lit = None
        if self.player.pipe:
            self.player.seek(seconds)
        else:
            self.play_from(seconds)

    def update_position(self, pos):
        total = self.cur_meeting.seconds or 0 if self.cur_meeting else 0
        self.pos_label.setText(f"{clock(pos)} / {clock(total)}")

    # -- actions ----------------------------------------------------------
    def current_markdown(self):
        return export_markdown(self.loaded_title, self.cur_meeting.started, self.cur_data)

    def copy_transcript(self):
        if not self.cur_data:
            return
        QGuiApplication.clipboard().setText(self.current_markdown())
        self.toast("Transcript copied.")


    def delete_meeting(self):
        folder, title = self.current, self.loaded_title
        if not ask(self, f"Move “{title}” to the Trash?",
                   "The audio and transcript go to the Trash. You can restore them from there.",
                   "Move to Trash", danger=True):
            return
        from PySide6.QtCore import QFile
        self.player.stop()
        if not QFile.moveToTrash(str(folder)):
            self.toast("Could not move it to the Trash. Open the folder and delete it there.")
            return
        self.current, self.cur_data = None, None
        self.list.clearSelection()
        self.show_page("home")
        self.refresh(sync=True)
        self.toast(f"Moved “{title}” to the Trash.")

    # -- errors -----------------------------------------------------------
    def show_error(self, folder):
        text = self.errors.get(folder)
        self.err_box.setVisible(bool(text))
        if text:
            self.err_title.setText("The transcript could not be written. The audio is safe.")
            self.err_text.setText(text + f"\n\nFull log: {folder / 'engine.log'}")

    def retry(self):
        if self.cur_data:
            self.redo_speakers(self.current)
        else:
            self.start_job(Job("finish", [str(self.current)], self.current, "Writing the transcript"))

    def redo_speakers(self, folder):
        people = str(self.people.value())  # as set when the button was pressed
        if self.cur_data and self.cur_data.get("edited") and folder == self.current:
            if not ask(self, "Redo speakers and lose your passage fixes?",
                       "Passages you moved to another speaker will be sorted out again from the voices. "
                       "Typed names are kept.", "Redo speakers"):
                return
        self.start_job(Job("speakers", ["--respeak", str(folder), "--speakers", people], folder,
                           "Telling speakers apart"))

    def add_second_recording(self, folder):
        if not folder:
            return
        start = Path.home() / "Downloads"
        path, _ = QFileDialog.getOpenFileName(
            self, "Choose the other device's recording of this meeting", str(start if start.exists() else Path.home()),
            "Recordings (*.zip *.m4a *.mp3 *.wav *.flac *.ogg *.opus *.aac *.webm *.mp4);;All files (*)")
        if not path:
            return
        if not ask(self, "Combine the two recordings?",
                   f"The transcript is rewritten from this recording and {Path(path).name}. Typed names are kept; "
                   "passages you moved by hand are sorted out again. A copy of the current transcript is kept "
                   "in the meeting folder. Takes about as long as transcribing the meeting.", "Combine"):
            return
        people = str(self.people.value())
        self.start_job(Job("speakers", ["--combine", str(folder), path, "--speakers", people], folder,
                           "Lining up the second recording"))

    def show_job_strip(self):
        j = self.job
        show = bool(j and self.page == "meeting" and (j.kind in ("suggest", "tidy") or
                                                      j.folder == self.current and j.kind in ("speakers", "finish")))
        self.job_strip.setVisible(show)
        if show:
            self.job_label.setText(f"{j.stage}…")
            self.job_bar.setValue(int(j.frac * 1000))

    # -- recording --------------------------------------------------------
    def toggle_record(self):
        if self.rec or self.demo:
            self.confirm_stop()
        else:
            self.start_recording()

    def confirm_stop(self):
        if self.rec and self.rec.samples / engine.RATE > 30:
            if not ask(self, "Stop recording and write the transcript?", "", "Stop and transcribe",
                       "Keep recording"):
                return
        self.stop_recording()

    def start_recording(self):
        choice = self.mic.currentData()
        self.state["mic"] = choice
        if self.mic_test:
            self.mic_test.stop()
            self.mic_test.thread.join(timeout=2)
        if self.test_player:
            self.test_player.stop()
        mic_id, problem = self.resolve_mic(choice)
        try:
            self.rec = capture.Recording(engine.NOTES / time.strftime("%Y-%m-%d_%H%M%S"), self.online.isChecked(),
                                         mic_id)
        except Exception as exc:
            self.rec = None
            self.release_bluetooth()
            self.toast(f"Could not start recording: {exc}")
            return
        self._news_seen = 0
        if problem:
            self.toast(problem)
        self.preview_view.clear()
        self.pause_btn.setChecked(False)
        self.work_job = None
        self.set_work_mode("live")
        self.refresh()
        self.show_page("work")
        self.list.clearSelection()
        if self.rec.note:
            self.toast(self.rec.note, seconds=15)
        self._live_last = None
        threading.Thread(target=capture.preview,
                         args=(self.rec, lambda t, n: post(lambda: self.append_preview(t, n))),
                         daemon=True).start()

    def on_pause(self, on):
        if self.rec:
            self.rec.paused = on
            self.rec.last_sound = time.monotonic()
        self.pause_btn.setText("Resume" if on else "Pause")

    def stop_recording(self):
        if self.demo:
            self.demo = None
            self.show_page("home")
            return
        rec, self.rec = self.rec, None
        if not rec:
            return
        rec.stop()
        self.release_bluetooth()
        self.meter.setValue(0)
        self.update_header()
        job = Job("record", [str(rec.folder)], rec.folder, "Writing the transcript")
        self.work_job = job
        self.set_work_mode("progress")
        self.start_job(job)
        self.refresh()
        self.show_page("work")

    def set_work_mode(self, mode):
        live = mode == "live"
        self.live_box.setVisible(live)
        self.prog_box.setVisible(not live)
        self.work_title.setText("Recording" if live else "Writing the transcript")

    def append_preview(self, text, name=None):
        """One line of the live preview. A name only when the voice library clearly knows the voice;
        it is left off while the same person carries on."""
        view = self.preview_view
        if name and name == self._live_last:
            cur = view.textCursor()  # the same person carrying on: same paragraph
            cur.movePosition(QTextCursor.End)
            cur.insertText(" " + text)
            view.setTextCursor(cur)
            view.ensureCursorVisible()
        elif name:
            color = SPEAKER_COLORS[sum(map(ord, name)) % len(SPEAKER_COLORS)]
            view.append(f'<b style="color:{color}">{esc(name)}</b>&nbsp;&nbsp;{esc(text)}')
        else:
            view.append(esc(text))  # a line of its own without a name: not sure who
        self._live_last = name

    def tick(self):
        self._ticks += 1
        r = self.rec
        if r:
            self.timer.setText(clock(r.samples / engine.RATE))
            self.meter.setValue(int(min(1.0, r.level * 12) * 1000))
            blink = int(time.monotonic() * 2) % 2 == 0 and not r.paused
            self.rec_dot.setStyleSheet("" if blink else "color: #f0a49f;")
            if len(r.news) > self._news_seen:
                self._news_seen = len(r.news)
                self.toast(r.news[-1][1], seconds=10)
            if r.mic_lost:
                msg = "No microphone right now: plug one in or pick one above. The recording carries on."
            elif r.failed:
                msg = "Computer audio stopped. The microphone is still recording."
            elif r.paused:
                msg = "Paused."
            elif time.monotonic() - r.last_sound > 15:
                msg = (f"No sound for 15 seconds from {capture.mic_label(r.mic_id, r.mic_name)}. "
                       "Pick another microphone above if it is the wrong one.")
            else:
                msg = f"Recording from {capture.mic_label(r.mic_id, r.mic_name)}."
            self.work_status.setText(msg)
        if self._ticks % 15 == 0:  # about every 3 s
            self.refresh()

    # -- engine jobs ------------------------------------------------------
    def start_job(self, job):
        self.queue.append(job)
        if job.folder:
            self.errors.pop(job.folder, None)
            if job.folder == self.current:
                self.show_error(job.folder)
        self.pump()
        self.refresh()
        if self.current:
            self.update_actions()
        self.show_job_strip()

    def pump(self):
        if self.job or not self.queue:
            return
        job = self.queue.pop(0)
        self.job = job
        job.snapshot = {p.name for p in self.notes.iterdir()} if job.kind == "import" else set()
        cmd = [*engine_command(), *job.args]
        if "--speakers" not in cmd:
            cmd += ["--speakers", str(self.people.value())]
        err = tempfile.TemporaryFile("w+", encoding="utf-8", errors="replace")
        try:
            job.proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=err, text=True, encoding="utf-8",
                                        errors="replace", env=engine_env(), **portable.background_process())
        except OSError as exc:
            self.job = None
            self.finish_job(job, None, f"Could not start the engine: {exc}")
            return

        def watch():
            done = None
            for line in job.proc.stdout:
                parts = line.rstrip("\n").split("\t")
                if parts[0] == "PROGRESS" and len(parts) >= 3:
                    try:
                        frac = float(parts[2])
                        post(lambda s=parts[1], f=frac: self.on_progress(job, s, f))
                    except ValueError:
                        pass
                elif parts[0] == "TIDIED" and len(parts) >= 3:
                    job.found.append((parts[1], int(parts[2]) if parts[2].isdigit() else 0))
                elif parts[0] == "SUGGESTED" and len(parts) >= 3:
                    job.found.append((parts[1], [] if parts[2] == "-" else parts[2].split(", ")))
                elif parts[0] == "DONE" and len(parts) >= 2:
                    done = Path(parts[1])
            rc = job.proc.wait()
            err.seek(0)
            tail = "".join(err.readlines()[-40:]).strip()
            err.close()
            post(lambda: self.finish_job(job, done if rc == 0 else None, tail, rc))

        threading.Thread(target=watch, daemon=True).start()

    def on_progress(self, job, stage, frac):
        job.stage, job.frac = stage, min(frac, 1.0)
        if job is self.work_job and self.page == "work":
            self.prog_stage.setText(f"{stage}…  {int(job.frac * 100)}%")
            self.prog_bar.setValue(int(job.frac * 1000))
        if job.folder == self.current or job.kind in ("suggest", "tidy"):
            self.show_job_strip()
        info = self.rows.get(job.folder) if job.folder else None
        if info:
            info.status, info.cls = self.status_of(info.m)
            row = self.row_widgets.get(job.folder)
            if row:
                row.update_row(info.m, info.status, info.cls, info.secs)

    def finish_job(self, job, done, tail, rc=1):
        if self.job is job:
            self.job = None
        if job.kind in ("suggest", "tidy"):
            if not job.cancelled:
                (self.finish_suggest if job.kind == "suggest" else self.finish_tidy)(job, done, tail)
                self.pump()  # start whatever queued behind it
            return
        folder = done.parent if done else job.folder
        if job.cancelled:
            return
        if folder and tail:
            try:
                (folder / "engine.log").write_text(tail + "\n", encoding="utf-8")
            except OSError:
                pass
        viewing_work = self.work_job is job and self.page == "work"
        if done:
            self.errors.pop(folder, None)
            self.refresh(sync=True)
            m = self.rows[folder].m if folder in self.rows else None
            if viewing_work or (self.current == folder and self.page == "meeting"):
                self.load_meeting(folder)
            elif m:
                self.toast(f"Transcript ready: {m.title}", "Open", lambda: self.load_meeting(folder))
        else:
            self.errors[folder or self.notes] = tail or f"The engine stopped without a transcript (exit {rc})."
            self.refresh(sync=True)
            self.toast("The transcript could not be written. The audio is safe.")
            if folder and folder.exists() and (viewing_work or self.current == folder):
                self.load_meeting(folder)
            elif viewing_work:
                self.show_page("home")
        self.pump()
        self.refresh()

    def pick_file(self):
        path, _ = QFileDialog.getOpenFileName(self, "Choose a recording", str(Path.home()),
                                              "Audio (*.m4a *.mp3 *.wav *.flac *.ogg *.opus *.aac *.wma *.webm "
                                              "*.mp4 *.mkv);;All files (*)")
        if path:
            job = Job("import", ["--import", path], None, "Transcribing " + Path(path).name)
            self.work_job = job
            self.set_work_mode("progress")
            self.prog_stage.setText(f"Preparing {Path(path).name}…")
            self.prog_bar.setValue(0)
            self.list.clearSelection()
            self.show_page("work")
            self.start_job(job)

    def suggest_all(self):
        """Name the voices the library knows in every meeting, as "?" suggestions."""
        if any(j.kind == "suggest" for j in ([self.job] if self.job else []) + self.queue):
            self.toast("Already looking for known voices.")
            return
        if not voicelib.people():
            self.toast("Name a few people first: the library has no voices yet.")
            return
        self.start_job(Job("suggest", ["--suggest", "all"], None, "Finding known voices"))
        self.toast("Looking for known voices in every meeting. Typed names and speakers stay as they are.")

    def tidy_all(self):
        """Give one- and two-word scraps back to the person talking around them, in meetings written
        before new transcripts did this by themselves (tidy.py)."""
        if any(j.kind == "tidy" for j in ([self.job] if self.job else []) + self.queue):
            self.toast("Already tidying.")
            return
        self.start_job(Job("tidy", ["--tidy", "all"], None, "Tidying short bits"))
        self.toast("Tidying short bits in every meeting. Each one keeps a copy, so it can be undone.")

    def finish_tidy(self, job, done, tail):
        self.show_job_strip()
        if not done:
            self.toast("Could not tidy: " + (tail.splitlines() or ["the engine stopped"])[-1])
            return
        self.refresh(sync=True)
        hits = [(self.notes / f, n) for f, n in job.found if n]
        if self.current and any(f == self.current for f, _ in hits) and self.page == "meeting":
            self.reload_current()
        total = sum(n for _, n in hits)
        if not total:
            self.toast("Nothing to tidy: every meeting is tidy already.")
            return
        self.toast(f"Gave {total} short bit{'s' * (total != 1)} in {len(hits)} meeting{'s' * (len(hits) != 1)} "
                   "back to the person talking around them.", "Undo",
                   lambda: self.undo_tidy([f for f, _ in hits]), seconds=15)

    def undo_tidy(self, folders):
        for folder in folders:
            backup = folder / "transcript-before-tidy.json"
            if backup.exists():
                backup.replace(folder / "transcript.json")
                engine.render(folder)
        self.refresh(sync=True)
        if self.current in folders and self.page == "meeting":
            self.reload_current()
        self.toast("Tidy undone.")

    def reload_current(self):
        self.cur_data = read_data(self.current)  # without stopping playback
        self.fill_chips()
        self.fill_transcript(keep_scroll=True)

    def finish_suggest(self, job, done, tail):
        self.show_job_strip()
        if not done:
            self.toast("Could not look for known voices: " + (tail.splitlines() or ["the engine stopped"])[-1])
            return
        self.refresh(sync=True)
        hits = [(f, n) for f, n in job.found if n]
        if self.current and any(f == self.current.name for f, _ in hits) and self.page == "meeting":
            self.cur_data = read_data(self.current)  # new chips, without stopping playback
            self.fill_chips()
            self.fill_transcript(keep_scroll=True)
        total = sum(len(n) for _, n in hits)
        self.toast(f"Suggested {total} name{'s' * (total != 1)} in {len(hits)} meeting{'s' * (len(hits) != 1)}. "
                   "Look for ? on the speaker chips." if total else "No new voices recognised in any meeting.")

    def learn_voices(self, folder):
        """Teach the voice library this meeting's names, in the background."""
        log = open(folder / "learn.log", "a", encoding="utf-8")
        subprocess.Popen(engine_command() + ["--learn", str(folder)], stdout=log, stderr=log, env=engine_env(),
                         **portable.quiet_process())

    def show_voices(self):
        dlg = QDialog(self)
        dlg.setWindowTitle("Voices")
        dlg.resize(500, 420)
        rows = QListWidget()
        where = label("", "meta", wrap=True, selectable=True)

        def fill():
            rows.clear()
            folks = sorted(voicelib.people().values(), key=lambda p: -p["seconds"])
            if not folks:
                rows.addItem("Nobody yet. Click a speaker in a meeting and type their name.")
            for p in folks:
                item = QListWidgetItem()
                line = QWidget()
                n = len(p["samples"])
                gone = QPushButton("Forget")
                gone.setToolTip("Delete this person's voice prints from the library")
                gone.clicked.connect(lambda _c=False, name=p["name"]: (voicelib.forget(name), fill()))
                line.setLayout(hbox(label(p["name"]), "stretch",
                                    label(f"{n} meeting{'s' * (n != 1)}, {clock(p['seconds'])} of speech", "meta"),
                                    gone, margins=(6, 4, 6, 4)))
                item.setSizeHint(line.sizeHint())
                rows.addItem(item)
                rows.setItemWidget(item, line)
            where.setText(f"Library folder: {voicelib.library_dir()}\nPut it in a synced folder "
                          "(OneDrive, Syncthing) to use the same voices on another computer.")

        def move():
            path = QFileDialog.getExistingDirectory(dlg, "Keep the voice library in…", str(Path.home()))
            if path:
                voicelib.set_library_dir(path)
                fill()

        other = QPushButton("Use another folder…")
        other.clicked.connect(move)
        opener = QPushButton("Open folder")
        opener.clicked.connect(lambda: (voicelib.library_dir().mkdir(parents=True, exist_ok=True),
                                        portable.open_path(voicelib.library_dir())))
        close = QPushButton("Close")
        close.clicked.connect(dlg.accept)
        lay = vbox(label("People you have named are recognised by voice in later meetings. Each name you type or "
                         "confirm teaches it a little more. Only voice prints are kept, never audio.", wrap=True),
                   spacing=8, margins=(12, 12, 12, 12))
        lay.addWidget(rows, 1)
        lay.addWidget(where)
        lay.addLayout(hbox(other, opener, "stretch", close))
        dlg.setLayout(lay)
        fill()
        self._voices_dialog = dlg
        dlg.exec()

    def show_names(self):
        """Names list: full names of the people in your meetings, for spelling names heard in
        introductions and for typing a name. Imported from a plain list, a roster or a Teams/Zoom
        attendance report; kept in staff-names.json beside the voices."""
        dlg = QDialog(self)
        dlg.setWindowTitle("Names list")
        dlg.resize(460, 420)
        rows = QListWidget()
        note = label("", "meta", wrap=True)

        def fill():
            rows.clear()
            names = voicelib.staff_names()
            if not names:
                rows.addItem("No names yet.")
            for n in names:
                item = QListWidgetItem()
                line = QWidget()
                gone = QPushButton("Remove")
                gone.clicked.connect(lambda _c=False, name=n: (
                    voicelib.save_staff_names([x for x in voicelib.staff_names() if x != name], "edited"), fill()))
                line.setLayout(hbox(label(n), "stretch", gone, margins=(6, 2, 6, 2)))
                item.setSizeHint(line.sizeHint())
                rows.addItem(item)
                rows.setItemWidget(item, line)
            clear.setEnabled(bool(names))

        def add():
            paths, _ = QFileDialog.getOpenFileNames(dlg, "Choose a list of names", str(Path.home()),
                                                    "Names (*.txt *.csv *.tsv);;All files (*)")
            done = []
            for path in paths:
                try:
                    names = voicelib.parse_names(voicelib.decode_text(Path(path).read_bytes()),
                                                 csv_like=path.lower().endswith(".csv"))
                    fresh = voicelib.add_staff_names(names, Path(path).name)
                    done.append(f"{Path(path).name}: {len(names)} name{'s' * (len(names) != 1)}, {fresh} new")
                except (OSError, ValueError) as e:
                    done.append(f"{Path(path).name}: could not read it ({e})")
            if done:
                note.setText("\n".join(done))
            fill()

        def clear_all():
            n = len(voicelib.staff_names())
            if ask(self, f"Remove all {n} names?", "Voices and names already in meetings stay.", "Remove all",
                   danger=True):
                voicelib.save_staff_names([], "cleared")
                fill()

        adder = QPushButton("Add from a file…")
        adder.clicked.connect(add)
        clear = QPushButton("Clear all")
        clear.clicked.connect(clear_all)
        close = QPushButton("Close")
        close.clicked.connect(dlg.accept)
        lay = vbox(label("Full names of the people in your meetings. When someone says “I'm Jordan”, a speaker "
                         "gets the one matching full name, spelled right; typing a name also offers these. Add a "
                         "plain list (one name per line), a roster, or a Teams or Zoom attendance report "
                         "(.txt, .csv). The names stay on this computer and sync with the voice library.",
                         wrap=True), spacing=8, margins=(12, 12, 12, 12))
        lay.addWidget(rows, 1)
        lay.addWidget(note)
        lay.addLayout(hbox(adder, clear, "stretch", close))
        dlg.setLayout(lay)
        fill()
        dlg.exec()

    def open_notes(self):
        self.notes.mkdir(parents=True, exist_ok=True)
        portable.open_path(self.notes)

    def about(self):
        QMessageBox.about(self, "Meeting Recorder", "Record a meeting, get a transcript. Everything stays on "
                                                    "this computer.")

    # -- window plumbing --------------------------------------------------
    def focus_search(self):
        self.search.setFocus()
        self.search.selectAll()

    def can_close(self):
        """True when the window may close. Asks first if work is in flight."""
        if self.rec:
            if ask(self, "A recording is running", "Stop it and write the transcript before closing?",
                   "Stop and transcribe", "Keep recording", danger=True):
                self.stop_recording()
            return False  # either way stay open; closing right after Stop would cancel the job
        if self.job or self.queue:
            if not ask(self, "A transcript is still being written", "If you close now it will show as Unfinished, "
                       "and you can finish it later from the library.", "Close anyway", "Keep waiting"):
                return False
            for j in [self.job, *self.queue]:
                if j:
                    j.cancelled = True
            if self.job and self.job.proc:
                self.job.proc.terminate()
            self.queue.clear()
        self.player.stop()
        if self.mic_test:
            self.mic_test.stop()
            self.mic_test.thread.join(timeout=2)
            self.mic_test = None
        self.release_bluetooth()
        return True

    def demo_recording(self):
        """Debug only: show the recording page with fake numbers."""
        self.demo = Path("demo")
        self.set_work_mode("live")
        self.timer.setText("23:41")
        self.meter.setValue(420)
        self.work_status.setText("Recording from the built-in microphone. The text below is a rough live preview.")
        self.preview_view.setPlainText("\n".join([
            "So the first item is the spring schedule and where we put the new cohort.",
            "Medical back office keeps Monday through Friday, eight to noon.",
            "Can we get a count of open desks before the leads follow-up goes out?",
            "I'll pull the numbers from the report this afternoon."]))
        self.show_page("work")


class Window(QMainWindow):
    def __init__(self):
        super().__init__()
        self.setWindowTitle("Meeting Recorder")
        icon = QIcon.fromTheme("audio-input-microphone")
        if not icon.isNull():
            self.setWindowIcon(icon)
        self.state = load_state()
        self.resize(int(self.state.get("w", 1100)), int(self.state.get("h", 720)))
        self.view = MainView(self, self.state)
        self.setCentralWidget(self.view)
        QShortcut(QKeySequence("Ctrl+F"), self, self.view.focus_search)
        QShortcut(QKeySequence("Ctrl+R"), self, self.view.toggle_record)
        QShortcut(QKeySequence.Copy, self, self.key_copy)
        self.view.refresh()

    def key_copy(self):
        """Ctrl+C outside a text field copies the whole transcript."""
        focus = QApplication.focusWidget()
        if isinstance(focus, QLineEdit):
            focus.copy()
        elif isinstance(focus, QTextEdit) and focus.textCursor().hasSelection():
            focus.copy()
        elif self.view.page == "meeting":
            self.view.copy_transcript()

    def closeEvent(self, ev):
        if not self.view.can_close():
            ev.ignore()
            return
        self.state.update({"w": self.width(), "h": self.height(), "max": self.isMaximized(),
                           "pane": self.view.splitter.sizes()[0]})
        save_state(self.state)
        ev.accept()


def light_palette(app):
    """One light look on every system, whatever the desktop theme is."""
    app.setStyle("Fusion")
    pal = QPalette()
    for role, color in ((QPalette.Window, "#ffffff"), (QPalette.WindowText, "#1c252e"), (QPalette.Base, "#ffffff"),
                        (QPalette.AlternateBase, "#f6f7f8"), (QPalette.Text, "#1c252e"),
                        (QPalette.Button, "#f3f5f7"), (QPalette.ButtonText, "#1c252e"),
                        (QPalette.Highlight, "#bfe9e3"), (QPalette.HighlightedText, "#1c252e"),
                        (QPalette.ToolTipBase, "#17212b"), (QPalette.ToolTipText, "#ffffff"),
                        (QPalette.PlaceholderText, "#8a949c")):
        pal.setColor(role, QColor(color))
    app.setPalette(pal)
    app.setStyleSheet(STYLE)


def single_instance(app):
    """Starting the app a second time brings the first window forward instead."""
    name = f"meeting-recorder-{getpass.getuser()}"
    probe = QLocalSocket()
    probe.connectToServer(name)
    if probe.waitForConnected(300):
        probe.write(b"show")
        probe.waitForBytesWritten(300)
        return None
    QLocalServer.removeServer(name)  # a stale socket from a crash
    server = QLocalServer(app)
    server.listen(name)
    return server


def screenshot(app, path, select, search, demo, delay=900):
    """Debug: build the window off screen, apply the requested view, write a PNG, exit."""
    win = Window()
    win.resize(1100, 720)
    win.show()

    def arrange():  # after the first library scan has landed
        if search:
            win.view.search.setText(search)
        if demo:
            win.view.demo_recording()
            win.view.update_header()
        elif select is not None:
            rows = win.view.visible_rows()
            if 0 <= select < len(rows):
                win.view.load_meeting(rows[select].m.folder)

    def snap():
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        win.grab().save(str(path))
        app.quit()

    QTimer.singleShot(delay // 2, arrange)
    QTimer.singleShot(delay, snap)
    return app.exec()


def main():
    global BRIDGE
    ap = argparse.ArgumentParser(description="Meeting Recorder")
    ap.add_argument("--screenshot", metavar="PATH")
    ap.add_argument("--select", type=int)
    ap.add_argument("--search")
    ap.add_argument("--demo-recording", action="store_true")
    args = ap.parse_args()
    NOTES.mkdir(parents=True, exist_ok=True)
    QGuiApplication.setDesktopFileName("meeting-recorder")
    app = QApplication(sys.argv[:1])
    app.setApplicationName("Meeting Recorder")
    BRIDGE = Bridge()
    BRIDGE.call.connect(lambda fn: fn(), Qt.QueuedConnection)
    light_palette(app)
    if args.screenshot:
        return screenshot(app, args.screenshot, args.select, args.search, args.demo_recording)
    server = None if os.environ.get("MEETING_NON_UNIQUE") else single_instance(app)
    if server is None and not os.environ.get("MEETING_NON_UNIQUE"):
        return 0  # the running window was asked to come forward
    win = Window()
    if win.state.get("max"):
        win.showMaximized()
    else:
        win.show()
    if server:
        def wake():
            conn = server.nextPendingConnection()
            conn.readyRead.connect(lambda: (conn.readAll(), win.showNormal(), win.raise_(), win.activateWindow()))
        server.newConnection.connect(wake)
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
