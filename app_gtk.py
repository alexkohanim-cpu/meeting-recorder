"""Meeting Recorder, GTK version (Linux only, kept as a fallback while the Qt app.py settles in): record a meeting, find it again later, copy or send the transcript.

Layout: a library of past meetings on the left, the selected meeting (or the live
recording) on the right. Listing and search live in library.py; transcription runs
in engine.py as a subprocess so this window never freezes.
"""
import argparse
import bisect
import json
import os
import queue
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import gi
import numpy as np

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, Gio, GLib, Gtk, Pango  # noqa: E402

import engine  # noqa: E402
import voices as voicelib  # noqa: E402
from library import (Library, SearchIndex, clock, date_words, default_title, display_names,  # noqa: E402,F401
                     export_markdown, group_of, parse_started, read_data, when_text, write_data)

HERE = Path(__file__).resolve().parent
NOTES = Path(os.environ.get("MEETING_NOTES_DIR") or engine.NOTES)
engine.NOTES = NOTES  # recordings and imports land where the library looks
CHUNK = engine.RATE // 5 * 2  # bytes in 0.2 s of 16-bit mono


def sources():
    out = subprocess.run(["pactl", "list", "short", "sources"], capture_output=True, text=True).stdout
    return [line.split("\t")[1] for line in out.splitlines() if "\t" in line]


def pick_mic():
    """Prefer a plugged-in USB/Bluetooth mic, then the laptop's digital mic array.

    The system default on this laptop is the empty headset jack, which records silence.
    """
    found = [s for s in sources() if not s.endswith(".monitor")]
    for key in ("usb", "bluez"):
        for s in found:
            if key in s:
                return s
    for s in found:
        if s.endswith("_6__source"):
            return s
    return None  # system default


def monitor_of_default_sink():
    sink = subprocess.run(["pactl", "get-default-sink"], capture_output=True, text=True).stdout.strip()
    return sink + ".monitor" if sink else None


def capture(device):
    cmd = ["parecord", "--raw", "--rate=16000", "--channels=1", "--format=s16le", "--latency-msec=100"]
    if device:
        cmd += ["-d", device]
    return subprocess.Popen(cmd, stdout=subprocess.PIPE)


class Recording:
    """Streams audio to disk as it arrives, so a crash never loses the meeting."""

    def __init__(self, computer_audio):
        self.folder = engine.NOTES / time.strftime("%Y-%m-%d_%H%M%S")
        self.folder.mkdir(parents=True)
        self.paused = False
        self.level = 0.0
        self.samples = 0
        self.last_sound = time.monotonic()
        self.failed = False
        self.stopping = False
        self.live = queue.Queue()
        self.procs, self.threads = [], []
        tracks = [("mic.pcm", pick_mic(), True)]
        if computer_audio:
            tracks.append(("computer.pcm", monitor_of_default_sink(), False))
        for name, device, is_mic in tracks:
            proc = capture(device)
            thread = threading.Thread(target=self._pump, args=(proc, self.folder / name, is_mic), daemon=True)
            thread.start()
            self.procs.append(proc)
            self.threads.append(thread)
        self.inhibit = None
        if shutil.which("systemd-inhibit"):
            self.inhibit = subprocess.Popen(
                ["systemd-inhibit", "--what=sleep:idle", "--who=Meeting Recorder",
                 "--why=Recording a meeting", "sleep", "infinity"])

    def _pump(self, proc, path, is_mic):
        with open(path, "wb") as f:
            while True:
                data = proc.stdout.read(CHUNK)
                if not data:
                    break
                if self.paused:
                    continue
                f.write(data)
                f.flush()
                x = np.frombuffer(data[: len(data) // 2 * 2], dtype=np.int16).astype(np.float32) / 32768
                if is_mic:
                    self.samples += len(x)
                    self.level = float(np.sqrt(np.mean(x**2))) if len(x) else 0.0
                    if self.level > 0.002:
                        self.last_sound = time.monotonic()
                    self.live.put(x)
        if not self.stopping:
            self.failed = True

    def stop(self):
        self.stopping = True
        for p in self.procs:
            p.terminate()
        for t in self.threads:
            t.join(timeout=5)
        if self.inhibit:
            self.inhibit.terminate()
        self.live.put(None)


def preview(rec, show):
    """Rough running text while recording, one line each time someone pauses."""
    try:
        detector, asr = engine.vad(), engine.recognizer(threads=2)
        pending = np.zeros(0, dtype=np.float32)
        while True:
            x = rec.live.get()
            if x is None:
                return
            pending = np.concatenate([pending, x])
            while len(pending) >= 512:
                detector.accept_waveform(pending[:512])
                pending = pending[512:]
            while not detector.empty():
                speech = np.array(detector.front.samples, dtype=np.float32)
                detector.pop()
                if rec.stopping:
                    return
                text = engine.decode(asr, speech).text.strip()
                if text:
                    GLib.idle_add(show, text)
    except Exception as exc:  # the preview must never take the recording down
        GLib.idle_add(show, f"[live preview stopped: {exc}. Recording continues.]")



# ---------------------------------------------------------------------------
# UI
# ---------------------------------------------------------------------------
NAVY, TEAL = "#003462", "#00B7A3"
SPEAKER_COLORS = ["#003462", "#0A8F82", "#B4501A", "#6B3FA0", "#B02A5B", "#3F6F1F", "#8A6A00", "#1F6FB2"]
APP_ID = os.environ.get("MEETING_APP_ID", "com.alexkohanim.MeetingRecorder")
STATE_FILE = Path.home() / ".config/meeting-recorder/state.json"

CSS = f"""
@define-color navy {NAVY};
@define-color teal {TEAL};
.sidebar-pane {{ background-color: #f6f7f8; border-right: 1px solid #d9dde1; }}
.sidebar-pane searchentry {{ margin: 10px 10px 6px 10px; }}
.group-header {{ font-size: 9pt; font-weight: bold; letter-spacing: 1px; color: #6b7680;
                 padding: 12px 14px 4px 14px; }}
.meeting-row {{ padding: 9px 14px; border-bottom: 1px solid #e6e9ec; }}
row:selected .meeting-row {{ background-color: alpha(@navy, 0.09); border-left: 3px solid @teal; }}
row:selected {{ background-color: transparent; }}
.row-title {{ font-weight: bold; font-size: 10.5pt; color: #1c252e; }}
.row-sub {{ font-size: 9pt; color: #66717b; }}
.row-snippet {{ font-size: 9pt; color: #3c4a56; font-style: italic; }}
.pill {{ font-size: 8pt; font-weight: bold; padding: 1px 8px; border-radius: 9px; }}
.pill-ok {{ background-color: #e3f6f3; color: #0a6d62; }}
.pill-warn {{ background-color: #fff0d6; color: #8a5a00; }}
.pill-busy {{ background-color: #dbe7f3; color: #003462; }}
.pill-rec {{ background-color: #fde1e1; color: #b3261e; }}
.pill-wait {{ background-color: #eceff1; color: #55616b; }}
.record-btn {{ background-image: none; background-color: #d93025; color: white; font-weight: bold;
               font-size: 11pt; padding: 6px 22px; border-radius: 20px; border: none;
               text-shadow: none; box-shadow: none; }}
.record-btn:hover {{ background-color: #e8453a; }}
.record-btn.recording {{ background-color: #7f1d17; }}
.meeting-title {{ font-size: 20pt; font-weight: bold; color: @navy; border: none;
                  background: transparent; box-shadow: none; padding: 2px 4px; }}
.meeting-title:focus {{ background-color: #fff; border-bottom: 2px solid @teal; }}
.meta {{ color: #66717b; font-size: 10pt; }}
.chip {{ border-radius: 14px; padding: 2px 10px; font-size: 10pt; background-image: none;
         background-color: #eef1f3; border: 1px solid #d9dde1; box-shadow: none; }}
.chip:hover {{ background-color: #e1e6ea; }}
textview.transcript {{ font-size: 12pt; }}
textview.transcript text {{ color: #1c252e; background-color: #ffffff; }}
.player {{ background-color: #f6f7f8; border-top: 1px solid #d9dde1; padding: 6px 12px; }}
.action-bar {{ padding: 6px 12px; border-top: 1px solid #e6e9ec; border-bottom: 1px solid #e6e9ec; }}
button.finish-btn {{ background-image: none; background-color: @navy; color: white; font-weight: bold;
                     border: none; text-shadow: none; box-shadow: none; padding: 6px 16px; }}
button.finish-btn:hover {{ background-color: #0a4a85; }}
button.finish-btn:disabled {{ background-color: #aab8c6; }}
.big-timer {{ font-size: 44pt; font-weight: bold; color: @navy; }}
.rec-dot {{ color: #d93025; font-size: 12pt; font-weight: bold; }}
levelbar trough {{ min-height: 10px; border-radius: 5px; background-color: #e6e9ec; border: none; }}
levelbar block.filled {{ background-color: @teal; border-radius: 5px; border: none; }}
levelbar block.empty {{ background-color: transparent; border: none; }}
progressbar trough {{ min-height: 10px; border-radius: 5px; }}
progressbar progress {{ min-height: 10px; border-radius: 5px; background-color: @teal; background-image: none; }}
.hint-title {{ font-size: 18pt; font-weight: bold; color: @navy; }}
.hint {{ font-size: 11pt; color: #55616b; }}
.toast {{ background-color: #17212b; color: #ffffff; padding: 10px 14px; border-radius: 10px;
          margin: 14px; box-shadow: 0 3px 12px rgba(0,0,0,0.35); }}
.toast label {{ color: #ffffff; }}
.toast button {{ color: #00B7A3; background-image: none; background-color: transparent; border: none;
                 box-shadow: none; text-shadow: none; font-weight: bold; }}
.err-box {{ background-color: #fdecea; border: 1px solid #f3b8b3; border-radius: 8px; padding: 10px 12px; }}
.warn-box {{ background-color: #fff6e0; border: 1px solid #f0d28a; border-radius: 8px; padding: 14px 16px; }}
.job-strip {{ background-color: #e8f0f8; padding: 8px 14px; }}
headerbar {{ min-height: 52px; }}
"""

TIPS = ("Tell the room you are recording. California requires everyone's consent for a confidential "
        "conversation.")


def load_state():
    try:
        return json.loads(STATE_FILE.read_text())
    except (OSError, ValueError):
        return {}


def save_state(state):
    try:
        STATE_FILE.parent.mkdir(parents=True, exist_ok=True)
        tmp = STATE_FILE.with_suffix(".tmp")
        tmp.write_text(json.dumps(state))
        tmp.replace(STATE_FILE)
    except OSError:
        pass


def word_at_position(words, ranges, line, col, end):
    """Word index at a place in the transcript text (line 2k is turn k's header, 2k+1 its words).
    end=True: the place is just after the selection, so give the last word before it."""
    turn = line // 2
    if turn >= len(ranges):
        return len(words) - 1 if end else None
    a, b = ranges[turn]
    if end and (line % 2 == 0 or col == 0):
        return a - 1  # stops at or inside a header: the words before this turn
    if line % 2 == 0:
        return a  # starts on a header: the whole turn
    pos = 0
    for i in range(a, b + 1):
        pos_end = pos + len(words[i]["w"])
        if (col - 1 if end else col) < pos_end:
            return i
        pos = pos_end + 1
    return b if end else b + 1


def engine_command():
    override = os.environ.get("MEETING_ENGINE_CMD")  # tests only: a fake engine
    return shlex.split(override) if override else [sys.executable, str(HERE / "engine.py")]


def label(text="", css=None, xalign=0.0, wrap=False, ellipsize=False, selectable=False):
    lbl = Gtk.Label(label=text, xalign=xalign)
    if css:
        for c in css.split():
            lbl.get_style_context().add_class(c)
    if wrap:
        lbl.set_line_wrap(True)
        lbl.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR)
    if ellipsize:
        lbl.set_ellipsize(Pango.EllipsizeMode.END)
    lbl.set_selectable(selectable)
    return lbl


def reveal(widget):
    """show_all() that also works on a widget flagged no_show_all."""
    widget.set_no_show_all(False)
    widget.show_all()
    widget.set_no_show_all(True)


def reparent(widget, container):
    parent = widget.get_parent()
    if parent is container:
        return
    if parent:
        parent.remove(widget)
    container.pack_start(widget, False, False, 0)
    widget.show()


class Job:
    """One engine run. Only one runs at a time; the rest wait in a queue."""

    def __init__(self, kind, args, folder=None, label=""):
        self.kind, self.args, self.folder, self.label = kind, args, folder, label
        self.frac, self.stage, self.proc = 0.0, "Starting", None
        self.snapshot = set()
        self.cancelled = False
        self.found = []  # suggest job: (meeting folder name, names suggested)


class Player:
    """GStreamer playbin around one audio file; absent GStreamer degrades to xdg-open."""

    def __init__(self, on_error):
        self.ok, self.path, self.pipe, self.on_error = False, None, None, on_error
        try:
            gi.require_version("Gst", "1.0")
            from gi.repository import Gst

            Gst.init(None)
            self.Gst = Gst
            self.ok = Gst.ElementFactory.make("playbin", None) is not None
        except (ValueError, ImportError):
            self.ok = False

    def load(self, path):
        if path == self.path:
            return True
        self.stop()
        if not self.ok:
            return False
        Gst = self.Gst
        self.pipe = Gst.ElementFactory.make("playbin", None)
        self.pipe.set_property("video-sink", Gst.ElementFactory.make("fakesink", None))
        if os.environ.get("MEETING_SILENT_PLAYER"):  # tests: play into a fakesink
            sink = Gst.ElementFactory.make("fakesink", None)
            sink.set_property("sync", True)
            self.pipe.set_property("audio-sink", sink)
        self.pipe.set_property("uri", Gio.File.new_for_path(str(path)).get_uri())
        bus = self.pipe.get_bus()
        bus.add_signal_watch()
        bus.connect("message::eos", self._eos)
        bus.connect("message::error", self._error)
        self.path = path
        self.pipe.set_state(Gst.State.PAUSED)
        self.pipe.get_state(2 * Gst.SECOND)
        return True

    def _eos(self, *_):
        self.pipe.set_state(self.Gst.State.PAUSED)
        self.pipe.seek_simple(self.Gst.Format.TIME, self.Gst.SeekFlags.FLUSH, 0)

    def _error(self, _bus, msg):
        err, _dbg = msg.parse_error()
        self.on_error(str(err))

    def playing(self):
        if not self.pipe:
            return False
        return self.pipe.get_state(0)[1] == self.Gst.State.PLAYING

    def play(self):
        if self.pipe:
            self.pipe.set_state(self.Gst.State.PLAYING)

    def pause(self):
        if self.pipe:
            self.pipe.set_state(self.Gst.State.PAUSED)

    def seek(self, seconds):
        if self.pipe:
            self.pipe.seek_simple(self.Gst.Format.TIME, self.Gst.SeekFlags.FLUSH | self.Gst.SeekFlags.ACCURATE,
                                  int(max(0, seconds) * self.Gst.SECOND))

    def position(self):
        if not self.pipe:
            return None
        ok, pos = self.pipe.query_position(self.Gst.Format.TIME)
        return pos / self.Gst.SECOND if ok else None

    def stop(self):
        if self.pipe:
            self.pipe.get_bus().remove_signal_watch()
            self.pipe.set_state(self.Gst.State.NULL)
        self.pipe, self.path = None, None


class MeetingRow(Gtk.ListBoxRow):
    def __init__(self, meeting):
        super().__init__()
        self.m = meeting
        self.matched, self.snippet = True, ""
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        box.get_style_context().add_class("meeting-row")
        top = Gtk.Box(spacing=8)
        self.title = label("", "row-title", ellipsize=True)
        self.pill = label("", "pill", xalign=0.5)
        self.pill.set_valign(Gtk.Align.CENTER)
        top.pack_start(self.title, True, True, 0)
        top.pack_end(self.pill, False, False, 0)
        self.sub = label("", "row-sub", ellipsize=True)
        self.snip = label("", "row-snippet", ellipsize=True)
        self.snip.set_no_show_all(True)
        box.pack_start(top, False, False, 0)
        box.pack_start(self.sub, False, False, 0)
        box.pack_start(self.snip, False, False, 0)
        self.add(box)
        self.show_all()
        self._pill_cls = None

    def update(self, meeting, status, cls, seconds=None):
        self.m = meeting
        self.title.set_text(meeting.title)
        parts = [when_text(meeting.started)]
        secs = seconds if seconds is not None else meeting.seconds
        if secs is not None:
            parts.append(clock(secs))
        if meeting.speakers:
            parts.append(f"{meeting.speakers} {'person' if meeting.speakers == 1 else 'people'}")
        self.sub.set_text(" · ".join(parts))
        self.pill.set_text(status)
        ctx = self.pill.get_style_context()
        if self._pill_cls:
            ctx.remove_class(self._pill_cls)
        self._pill_cls = "pill-" + cls
        ctx.add_class(self._pill_cls)

    def set_snippet(self, text):
        self.snip.set_text(text)
        self.snip.set_visible(bool(text))


class MainView(Gtk.Paned):
    """Everything inside the window: library on the left, content on the right."""

    def __init__(self, window=None, state=None):
        super().__init__(orientation=Gtk.Orientation.HORIZONTAL)
        self.win = window
        self.state = state or {}
        self.notes = NOTES
        self.lib = Library(self.notes)
        self.index = SearchIndex()
        self.rows = {}  # folder -> MeetingRow
        self.query = ""
        self.rec = None
        self.demo = None
        self.job = None
        self.queue = []
        self.errors = {}  # folder -> text of the last engine failure
        self.current = None  # folder shown in the meeting view
        self.page = "home"
        self.work_job = None  # job whose progress the work page shows
        self.cur_data = None
        self.cur_meeting = None
        self._sel_guard = False
        self._scanning = False
        self._again = False
        self._toast_id = 0
        self._ticks = 0
        self._dragging = False
        self._shown_playing = None
        self.player = Player(self.toast_player_error)

        self.header = self.build_header()
        self.people_box, self.people, self.online = self.build_options()
        self.build_sidebar()
        self.build_content()
        self.pack1(self.sidebar, False, False)
        self.pack2(self.overlay, True, False)
        self.set_position(int(self.state.get("pane", 340)))
        self.sidebar.set_size_request(260, -1)
        GLib.timeout_add(200, self.tick)
        GLib.timeout_add(80, self.play_tick)
        self.show_page("home")

    # -- construction -----------------------------------------------------
    def build_header(self):
        hb = Gtk.HeaderBar()
        hb.set_show_close_button(True)
        hb.set_title("Meeting Recorder")
        self.record_btn = Gtk.Button(label="●  Record")
        self.record_btn.get_style_context().add_class("record-btn")
        self.record_btn.set_tooltip_text("Start recording (Ctrl+R)")
        self.record_btn.connect("clicked", lambda _: self.toggle_record())
        hb.pack_start(self.record_btn)

        pop = Gtk.Popover()
        col = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, margin=8)
        for text, fn in (("Transcribe a file…", self.pick_file), ("Voices…", self.show_voices),
                         ("Suggest names in all meetings", self.suggest_all),
                         ("Open notes folder", self.open_notes), ("About", self.about)):
            b = Gtk.ModelButton(text=text)
            b.connect("clicked", lambda _b, fn=fn: (pop.popdown(), fn()))
            col.pack_start(b, False, False, 0)
        col.show_all()
        pop.add(col)
        menu = Gtk.MenuButton(popover=pop)
        menu.add(Gtk.Image.new_from_icon_name("open-menu-symbolic", Gtk.IconSize.BUTTON))
        hb.pack_end(menu)
        return hb

    def build_options(self):
        box = Gtk.Box(spacing=6)
        box.pack_start(label("People"), False, False, 0)
        spin = Gtk.SpinButton.new_with_range(0, 15, 1)
        spin.set_width_chars(5)
        spin.set_numeric(False)  # lets 0 show the word "Auto"
        spin.set_tooltip_text("Leave on Auto. If a meeting shows the wrong number of speakers, set the real "
                              "number and press Redo speakers.")
        spin.connect("output", lambda s: (s.set_text("Auto" if s.get_value_as_int() == 0
                                                     else str(s.get_value_as_int())), True)[1])
        spin.set_text("Auto")
        box.pack_start(spin, False, False, 0)
        online = Gtk.CheckButton(label="Online call (also record computer audio)")
        online.set_tooltip_text("Tick for Teams, Zoom or Meet so the other side is recorded too. "
                                "Headphones avoid an echo.")
        return box, spin, online

    def build_sidebar(self):
        side = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        side.get_style_context().add_class("sidebar-pane")
        self.search = Gtk.SearchEntry(placeholder_text="Search meetings (Ctrl+F)")
        self.search.connect("search-changed", self.on_search)
        self.search.connect("stop-search", lambda _: self.search.set_text(""))
        side.pack_start(self.search, False, False, 0)

        self.list = Gtk.ListBox()
        self.list.set_selection_mode(Gtk.SelectionMode.SINGLE)
        self.list.set_sort_func(lambda a, b: (a.m.started < b.m.started) - (a.m.started > b.m.started))
        self.list.set_header_func(self.row_header)
        self.list.set_filter_func(self.row_filter)
        self.list.connect("row-selected", self.on_row_selected)
        scroll = Gtk.ScrolledWindow()
        scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        scroll.add(self.list)

        self.empty_lib = self.hint_box("No meetings yet",
                                       "Press Record when your next meeting starts. It will show up here.")
        self.no_match = self.hint_box("No matches", "Try a different word, a person's name or a date.")
        self.no_match_title = self.no_match.get_children()[0]
        self.side_stack = Gtk.Stack()
        self.side_stack.add_named(scroll, "list")
        self.side_stack.add_named(self.empty_lib, "empty")
        self.side_stack.add_named(self.no_match, "nomatch")
        side.pack_start(self.side_stack, True, True, 0)
        self.sidebar = side

    def hint_box(self, title, text):
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6, valign=Gtk.Align.CENTER, margin=24)
        head = label("", "row-title", xalign=0.5, wrap=True)
        head.set_markup(f"<b>{GLib.markup_escape_text(title)}</b>")
        body = label(text, "hint", xalign=0.5, wrap=True)
        for w in (head, body):
            w.set_justify(Gtk.Justification.CENTER)
            box.pack_start(w, False, False, 0)
        return box

    def build_content(self):
        self.stack = Gtk.Stack()
        self.stack.set_transition_type(Gtk.StackTransitionType.CROSSFADE)
        self.stack.set_transition_duration(120)
        self.stack.add_named(self.build_home(), "home")
        self.stack.add_named(self.build_work(), "work")
        self.stack.add_named(self.build_meeting(), "meeting")
        self.overlay = Gtk.Overlay()
        self.overlay.add(self.stack)
        self.toast_label = label("", wrap=True)
        self.toast_label.set_max_width_chars(70)
        self.toast_action = Gtk.Button()
        self.toast_action.set_no_show_all(True)
        close = Gtk.Button.new_from_icon_name("window-close-symbolic", Gtk.IconSize.BUTTON)
        close.connect("clicked", lambda _: self.toast_rev.set_reveal_child(False))
        tbox = Gtk.Box(spacing=10)
        tbox.get_style_context().add_class("toast")
        tbox.pack_start(self.toast_label, False, False, 0)
        tbox.pack_start(self.toast_action, False, False, 0)
        tbox.pack_start(close, False, False, 0)
        self.toast_rev = Gtk.Revealer(halign=Gtk.Align.CENTER, valign=Gtk.Align.END)
        self.toast_rev.set_transition_type(Gtk.RevealerTransitionType.SLIDE_UP)
        self.toast_rev.add(tbox)
        self.overlay.add_overlay(self.toast_rev)
        self.overlay.set_overlay_pass_through(self.toast_rev, True)
        self._toast_cb = None
        self.toast_action.connect("clicked", lambda _: self._toast_cb and self._toast_cb())

    def build_home(self):
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12, valign=Gtk.Align.CENTER,
                      halign=Gtk.Align.CENTER, margin=32)
        icon = Gtk.Image.new_from_icon_name("audio-input-microphone-symbolic", Gtk.IconSize.DIALOG)
        icon.set_pixel_size(64)
        box.pack_start(icon, False, False, 0)
        box.pack_start(label("Ready when you are", "hint-title", xalign=0.5), False, False, 0)
        self.home_hint = label("Press Record (Ctrl+R) when the meeting starts. Everything stays on this laptop. "
                               "Pick a past meeting on the left to read it.", "hint", xalign=0.5, wrap=True)
        self.home_hint.set_justify(Gtk.Justification.CENTER)
        self.home_hint.set_max_width_chars(60)
        box.pack_start(self.home_hint, False, False, 0)
        self.home_opts = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, halign=Gtk.Align.CENTER,
                                 margin_top=10)
        box.pack_start(self.home_opts, False, False, 0)
        tip = label(TIPS, "row-sub", xalign=0.5, wrap=True)
        tip.set_justify(Gtk.Justification.CENTER)
        tip.set_max_width_chars(70)
        tip.set_margin_top(18)
        box.pack_start(tip, False, False, 0)
        return box

    def build_work(self):
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10, margin=24)
        self.work_title = label("Recording", "hint-title")
        box.pack_start(self.work_title, False, False, 0)

        # live recording controls
        self.live_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        trow = Gtk.Box(spacing=14)
        self.timer = label("0:00", "big-timer")
        trow.pack_start(self.timer, False, False, 0)
        self.rec_dot = label("● REC", "rec-dot")
        self.rec_dot.set_valign(Gtk.Align.CENTER)
        trow.pack_start(self.rec_dot, False, False, 0)
        self.pause_btn = Gtk.ToggleButton(label="Pause")
        self.pause_btn.set_valign(Gtk.Align.CENTER)
        self.pause_btn.connect("toggled", self.on_pause)
        trow.pack_end(self.pause_btn, False, False, 0)
        self.live_box.pack_start(trow, False, False, 0)
        self.meter = Gtk.LevelBar()
        self.meter.set_min_value(0)
        self.meter.set_max_value(1)
        self.live_box.pack_start(self.meter, False, False, 0)
        self.work_status = label("", "meta", wrap=True)
        self.live_box.pack_start(self.work_status, False, False, 0)
        self.work_opts = Gtk.Box(spacing=18)
        self.live_box.pack_start(self.work_opts, False, False, 0)
        self.live_box.pack_start(label("Rough live preview. The final transcript will be more accurate.",
                                       "row-sub"), False, False, 0)
        pscroll = Gtk.ScrolledWindow()
        pscroll.set_shadow_type(Gtk.ShadowType.IN)
        self.preview_view = Gtk.TextView(editable=False, wrap_mode=Gtk.WrapMode.WORD_CHAR, left_margin=10,
                                         right_margin=10, top_margin=8, bottom_margin=8, cursor_visible=False)
        self.preview_view.get_style_context().add_class("transcript")
        pscroll.add(self.preview_view)
        self.live_box.pack_start(pscroll, True, True, 0)
        self.stop_btn = Gtk.Button(label="■  Stop and transcribe")
        self.stop_btn.get_style_context().add_class("record-btn")
        self.stop_btn.connect("clicked", lambda _: self.stop_recording())
        self.live_box.pack_start(self.stop_btn, False, False, 0)
        box.pack_start(self.live_box, True, True, 0)

        # transcription progress
        self.prog_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12, valign=Gtk.Align.CENTER)
        self.prog_box.set_no_show_all(True)
        self.prog_stage = label("Starting…", "hint", wrap=True)
        self.prog_bar = Gtk.ProgressBar()
        self.prog_note = label("The audio is saved. You can open other meetings or start a new recording "
                               "while this finishes. The meeting opens here when it is ready.", "row-sub", wrap=True)
        self.prog_box.pack_start(self.prog_stage, False, False, 0)
        self.prog_box.pack_start(self.prog_bar, False, False, 0)
        self.prog_box.pack_start(self.prog_note, False, False, 0)
        box.pack_start(self.prog_box, True, True, 0)
        return box

    def build_meeting(self):
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        head = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4, margin_start=22, margin_end=22,
                       margin_top=14, margin_bottom=8)
        self.title_entry = Gtk.Entry()
        self.title_entry.get_style_context().add_class("meeting-title")
        self.title_entry.set_placeholder_text("Meeting title")
        self.title_entry.connect("activate", lambda e: (self.commit_title(), self.text_view.grab_focus()))
        self.title_entry.connect("focus-out-event", lambda *_: self.commit_title() and False)
        head.pack_start(self.title_entry, False, False, 0)
        self.meta = label("", "meta")
        head.pack_start(self.meta, False, False, 0)
        self.chips = Gtk.FlowBox()
        self.chips.set_selection_mode(Gtk.SelectionMode.NONE)
        self.chips.set_max_children_per_line(10)
        self.chips.set_column_spacing(6)
        self.chips.set_row_spacing(4)
        self.chips.set_homogeneous(False)
        self.chips.set_halign(Gtk.Align.FILL)
        self.chips.set_hexpand(True)
        head.pack_start(self.chips, False, False, 2)
        box.pack_start(head, False, False, 0)

        bar = Gtk.Box(spacing=8)
        bar.get_style_context().add_class("action-bar")
        self.btn_copy = Gtk.Button(label="Copy")
        self.btn_copy.set_tooltip_text("Copy the transcript (Ctrl+C)")
        self.btn_copy.connect("clicked", lambda _: self.copy_transcript())
        self.btn_speakers = Gtk.Button(label="Redo speakers")
        self.btn_speakers.set_tooltip_text(
            "Sort out who said what again, using the People number beside this button (Auto lets the app "
            "guess). About a minute per hour of meeting. The words and typed names are kept.")
        self.btn_speakers.connect("clicked", lambda _: self.redo_speakers(self.current))
        self.meet_opts = Gtk.Box()
        self.btn_folder = Gtk.Button(label="Open folder")
        self.btn_folder.connect("clicked", lambda _: subprocess.Popen(["xdg-open", str(self.current)]))
        self.btn_delete = Gtk.Button(label="Delete")
        self.btn_delete.get_style_context().add_class("destructive-action")
        self.btn_delete.connect("clicked", lambda _: self.delete_meeting())
        for b in (self.btn_copy, self.meet_opts, self.btn_speakers, self.btn_folder):
            bar.pack_start(b, False, False, 0)
        bar.pack_end(self.btn_delete, False, False, 0)
        box.pack_start(bar, False, False, 0)

        self.job_strip = Gtk.Box(spacing=12)
        self.job_strip.get_style_context().add_class("job-strip")
        self.job_strip.set_no_show_all(True)
        self.job_label = label("", "meta")
        self.job_bar = Gtk.ProgressBar()
        self.job_bar.set_valign(Gtk.Align.CENTER)
        self.job_strip.pack_start(self.job_label, False, False, 0)
        self.job_strip.pack_start(self.job_bar, True, True, 0)
        box.pack_start(self.job_strip, False, False, 0)

        self.err_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6, margin=14)
        self.err_box.get_style_context().add_class("err-box")
        self.err_box.set_no_show_all(True)
        self.err_title = label("", "row-title", wrap=True)
        self.err_text = label("", "row-sub", wrap=True, selectable=True)
        retry = Gtk.Button(label="Try again", halign=Gtk.Align.START)
        retry.connect("clicked", lambda _: self.retry())
        for w in (self.err_title, self.err_text, retry):
            self.err_box.pack_start(w, False, False, 0)
        box.pack_start(self.err_box, False, False, 0)

        # transcript
        self.text_view = Gtk.TextView(editable=False, wrap_mode=Gtk.WrapMode.WORD_CHAR, cursor_visible=False,
                                      left_margin=22, right_margin=22, top_margin=6, bottom_margin=18)
        self.text_view.get_style_context().add_class("transcript")
        self.text_view.set_pixels_inside_wrap(4)
        buf = self.text_view.get_buffer()
        self.tag_ts = buf.create_tag("ts", foreground="#5d6b76", size_points=10)
        self.tag_head = buf.create_tag("head", pixels_above_lines=16, pixels_below_lines=2)
        self.tag_now = buf.create_tag("now", background="#cdeee9")  # the word being played (teal tint)
        self.word_marks = None  # buffer (start, end) offset of every word, when known
        self.lit = None
        self.spk_tags = [buf.create_tag(f"spk{i}", foreground=c, weight=Pango.Weight.BOLD)
                         for i, c in enumerate(SPEAKER_COLORS)]
        self.text_view.connect("button-release-event", self.on_text_click)
        self.text_view.connect("motion-notify-event", self.on_text_motion)
        self.text_view.connect("copy-clipboard", self.on_text_copy)
        self.text_view.connect("populate-popup", self.on_text_menu)
        self.text_scroll = Gtk.ScrolledWindow()
        self.text_scroll.add(self.text_view)

        # unfinished notice
        self.unfinished = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10, margin=22,
                                  valign=Gtk.Align.START)
        warn = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        warn.get_style_context().add_class("warn-box")
        warn.pack_start(label("This recording has no transcript yet", "row-title"), False, False, 0)
        warn.pack_start(label("The audio is safe on this laptop. The recording or the transcription was "
                              "interrupted. Finish it to get the transcript.", "hint", wrap=True), False, False, 0)
        self.fin_opts = Gtk.Box(spacing=12)
        warn.pack_start(self.fin_opts, False, False, 0)
        self.btn_finish = Gtk.Button(label="Finish transcript", halign=Gtk.Align.START)
        self.btn_finish.get_style_context().add_class("finish-btn")
        self.btn_finish.connect("clicked", lambda _: self.start_job(
            Job("finish", [str(self.current)], self.current, "Writing the transcript")))
        warn.pack_start(self.btn_finish, False, False, 0)
        self.unfinished.pack_start(warn, False, False, 0)

        mid = Gtk.Stack()
        mid.add_named(self.text_scroll, "text")
        mid.add_named(self.unfinished, "unfinished")
        self.mid = mid
        box.pack_start(mid, True, True, 0)

        # player
        self.player_bar = Gtk.Box(spacing=10)
        self.player_bar.get_style_context().add_class("player")
        self.player_bar.set_no_show_all(True)
        self.play_btn = Gtk.Button.new_from_icon_name("media-playback-start-symbolic", Gtk.IconSize.BUTTON)
        self.play_btn.connect("clicked", lambda _: self.toggle_play())
        self.seek = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 100, 1)
        self.seek.set_draw_value(False)
        self.seek.connect("change-value", self.on_seek)
        self.seek.connect("button-press-event", lambda *_: setattr(self, "_dragging", True) or False)
        self.seek.connect("button-release-event", lambda *_: setattr(self, "_dragging", False) or False)
        self.pos_label = label("0:00 / 0:00", "meta")
        self.player_bar.pack_start(self.play_btn, False, False, 0)
        self.player_bar.pack_start(self.seek, True, True, 0)
        self.player_bar.pack_start(self.pos_label, False, False, 0)
        box.pack_start(self.player_bar, False, False, 0)
        return box

    # -- pages ------------------------------------------------------------
    def show_page(self, page):
        self.page = page
        if page == "meeting":
            self.stack.set_visible_child_name("meeting")
        else:
            self.player.stop()
            self.stack.set_visible_child_name(page)
        if page == "home":
            reparent(self.people_box, self.home_opts)
            reparent(self.online, self.home_opts)
            self.online.set_sensitive(True)
        elif page == "work":
            reparent(self.people_box, self.work_opts)
            reparent(self.online, self.work_opts)
            self.online.set_sensitive(self.rec is None and self.demo is None)
        self.update_header()

    def update_header(self):
        ctx = self.record_btn.get_style_context()
        if self.rec or self.demo:
            self.record_btn.set_label("■  Stop")
            self.record_btn.set_tooltip_text("Stop and transcribe (Ctrl+R)")
            ctx.add_class("recording")
        else:
            self.record_btn.set_label("●  Record")
            self.record_btn.set_tooltip_text("Start recording (Ctrl+R)")
            ctx.remove_class("recording")

    def toast(self, text, action=None, cb=None, seconds=8):
        self.toast_label.set_text(text)
        self._toast_cb = cb
        self.toast_action.set_visible(bool(action))
        if action:
            self.toast_action.set_label(action)
        self.toast_rev.set_reveal_child(True)
        self._toast_id += 1
        mine = self._toast_id
        if seconds:
            GLib.timeout_add_seconds(seconds, lambda: (mine == self._toast_id and
                                                      self.toast_rev.set_reveal_child(False)) and False)

    def toast_player_error(self, text):
        self.toast("Could not play the audio here: " + text)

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
                GLib.idle_add(self.apply_scan, ms)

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
            row = self.rows.get(m.folder)
            if row is None:
                row = MeetingRow(m)
                self.rows[m.folder] = row
                self.list.add(row)
            status, cls = self.status_of(m)
            secs = self.rec.samples / engine.RATE if self.rec and m.folder == self.rec.folder else None
            row.update(m, status, cls, secs)
        for folder in [f for f in self.rows if f not in seen]:
            row = self.rows.pop(folder)
            self.list.remove(row)
        self.list.invalidate_sort()
        self.list.invalidate_headers()
        self.list.invalidate_filter()
        self.update_empty()
        cur = self.rows.get(self.current) if self.current else None
        if cur and self.page == "meeting" and cur.m.ready and self.cur_data is None:
            self.load_meeting(self.current)  # finished elsewhere
        if self._again:
            self._again = False
            self.refresh()

    def row_header(self, row, before):
        g = group_of(row.m.started)
        if before is None or group_of(before.m.started) != g:
            row.set_header(label(g[1].upper(), "group-header"))
            row.get_header().show()
        else:
            row.set_header(None)

    def row_filter(self, row):
        if not self.query:
            row.matched = True
            row.set_snippet("")
            return True
        ok, snippet = self.index.match(row.m, self.query)
        row.matched = ok
        row.set_snippet(snippet if ok else "")
        return ok

    def on_search(self, entry):
        self.query = entry.get_text().strip()
        self.list.invalidate_filter()
        self.update_empty()

    def update_empty(self):
        if not self.rows:
            self.side_stack.set_visible_child_name("empty")
        elif self.query and not any(r.matched for r in self.rows.values()):
            self.no_match_title.set_markup(f"<b>No matches for “{GLib.markup_escape_text(self.query)}”</b>")
            self.side_stack.set_visible_child_name("nomatch")
        else:
            self.side_stack.set_visible_child_name("list")

    def select_folder(self, folder):
        row = self.rows.get(folder)
        if row:
            self.list.select_row(row)

    def on_row_selected(self, _list, row):
        if row is None or self._sel_guard:
            return
        m = row.m
        if self.rec and m.folder == self.rec.folder or self.demo and m.folder == self.demo:
            self.show_page("work")
            return
        if self.job and self.job.kind in ("record", "import") and self.job.folder == m.folder \
                and self.work_job is self.job:
            self.show_page("work")
            return
        self.load_meeting(m.folder)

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
        self.title_entry.set_text(m.title)
        self.title_entry.set_sensitive(ready and not busy)
        self.loaded_title = m.title
        self.meta.set_text(self.meta_line(m))
        self.fill_chips()
        self.fill_transcript()
        self.mid.set_visible_child_name("text" if ready else "unfinished")
        reparent(self.people_box, self.meet_opts if ready else self.fin_opts)
        self.update_actions()
        self.show_error(folder)
        self.show_job_strip()
        has_audio = m.has_audio
        if has_audio and self.player.ok and ready:
            reveal(self.player_bar)
        else:
            self.player_bar.hide()
        if has_audio and self.player.ok:
            self.seek.set_range(0, max(1.0, m.seconds or 1))
            self.seek.set_value(0)
            self.update_position(0)
            self.play_btn.set_image(Gtk.Image.new_from_icon_name("media-playback-start-symbolic",
                                                                 Gtk.IconSize.BUTTON))
        self.show_page("meeting")
        if folder in self.rows and self.list.get_selected_row() is not self.rows[folder]:
            self._sel_guard = True
            self.list.select_row(self.rows[folder])
            self._sel_guard = False

    def meta_line(self, m):
        parts = [m.started.strftime("%A, %B %-d, %Y, %-I:%M %p")]
        if m.seconds is not None:
            parts.append(clock(m.seconds))
        if m.ready and m.speakers is not None:
            parts.append(f"{m.speakers} {'person' if m.speakers == 1 else 'people'}")
        elif not m.ready:
            parts.append("Unfinished")
        return "  ·  ".join(parts)

    def update_actions(self):
        ready = self.cur_data is not None
        busy = self.job is not None and self.job.folder == self.current
        recording = self.rec is not None
        for b in (self.btn_copy, self.meet_opts, self.btn_speakers):
            b.set_visible(ready)
        self.btn_speakers.set_sensitive(ready and not busy and not recording and self.cur_meeting.has_audio)
        self.btn_finish.set_sensitive(not busy and not recording and self.current not in
                                      [j.folder for j in self.queue])
        self.btn_delete.set_sensitive(not busy)
        self.btn_folder.set_sensitive(True)

    def fill_chips(self):
        for c in self.chips.get_children():
            self.chips.remove(c)
        data = self.cur_data
        if not data:
            return
        order, who = display_names(data)
        talk = {}
        for t in data["turns"]:
            talk[t["spk"]] = talk.get(t["spk"], 0) + (t["end"] - t["start"])
        everyone = getattr(self, "chips_all_for", None) == self.current
        keep = sorted(range(len(order)), key=lambda i: -talk.get(order[i], 0))[:None if everyone else 8]
        for i in sorted(keep):
            btn = Gtk.Button()
            btn.get_style_context().add_class("chip")
            color = SPEAKER_COLORS[i % len(SPEAKER_COLORS)]
            lbl = Gtk.Label()
            score = data.get("guessed", {}).get(str(order[i]))
            mark = " <span foreground='#5f6b75'>?</span>" if score is not None else ""
            lbl.set_markup(f"<span foreground='{color}'>●</span> {GLib.markup_escape_text(who[i])}{mark}")
            btn.add(lbl)
            btn.set_tooltip_text(f"Recognised by voice ({score:.0%} match). Click to confirm or correct."
                                 if score is not None else "Click to rename this speaker")
            btn.connect("clicked", self.rename_popover, order[i], who[i], i)
            self.chips.add(btn)
        if len(order) > len(keep):
            more = Gtk.Button(label=f"+ {len(order) - len(keep)} quieter voices")
            more.get_style_context().add_class("flat")
            more.set_tooltip_text("Show every speaker so you can name them")

            def show_all(_b):
                self.chips_all_for = self.current
                self.fill_chips()

            more.connect("clicked", show_all)
            self.chips.add(more)
        self.chips.show_all()

    def rename_popover(self, btn, spk, shown, index):
        pop = Gtk.Popover(relative_to=btn)
        box = Gtk.Box(spacing=6, margin=10)
        entry = Gtk.Entry(text=self.cur_data["names"].get(str(spk), ""), placeholder_text=f"Speaker {index + 1}")
        entry.set_width_chars(22)
        known = Gtk.ListStore(str)
        for n in sorted(voicelib.names(), key=str.lower):
            known.append([n])
        completion = Gtk.EntryCompletion(model=known, text_column=0, inline_completion=True, popup_single_match=False)
        entry.set_completion(completion)  # the same spelling every time keeps one person one person
        guessed = str(spk) in self.cur_data.get("guessed", {})
        save = Gtk.Button(label="Confirm" if guessed else "Rename")
        if guessed:
            entry.connect("changed", lambda e: save.set_label(
                "Confirm" if e.get_text().strip() == self.cur_data["names"].get(str(spk)) else "Rename"))
        save.get_style_context().add_class("suggested-action")

        def commit(*_):
            self.rename_speaker(spk, entry.get_text().strip())
            pop.popdown()

        entry.connect("activate", commit)
        save.connect("clicked", commit)
        box.pack_start(entry, True, True, 0)
        box.pack_start(save, False, False, 0)
        pop.add(box)
        box.show_all()
        pop.popup()
        entry.grab_focus()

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
        new = self.title_entry.get_text().strip()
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
        started = parse_started(folder)
        self.loaded_title = new or default_title(folder, started)
        if not new:
            self.title_entry.set_text(self.loaded_title)
        self.refresh()
        return False

    def fill_transcript(self, keep_scroll=False):
        buf = self.text_view.get_buffer()
        adj = self.text_scroll.get_vadjustment()
        pos = adj.get_value()
        buf.set_text("")
        data = self.cur_data
        if not data:
            return
        order, who = display_names(data)
        idx = {s: i for i, s in enumerate(order)}
        turns = data.get("turns", [])
        words = data.get("words") or []
        ranges = engine.turn_words(words) if words else []
        marks = [] if len(ranges) == len(turns) else None
        self.lit = None
        if not turns:
            buf.insert(buf.get_end_iter(), "No speech was recognised. Play the audio to check the microphone.")
        for k, t in enumerate(turns):
            i = idx[t["spk"]]
            end = buf.get_end_iter()
            buf.insert_with_tags(end, who[i], self.spk_tags[i % len(self.spk_tags)], self.tag_head)
            buf.insert_with_tags(buf.get_end_iter(), "   ", self.tag_head)
            buf.insert_with_tags(buf.get_end_iter(), f"▶ {clock(t['start'])}", self.tag_ts, self.tag_head)
            start = buf.get_end_iter().get_offset() + 1
            buf.insert(buf.get_end_iter(), "\n" + t["text"] + "\n")
            if marks is not None:
                a, b = ranges[k]
                if " ".join(w["w"] for w in words[a:b + 1]) != t["text"]:
                    marks = None  # stored turns differ from the words: no word highlighting
                    continue
                for w in words[a:b + 1]:
                    marks.append((start, start + len(w["w"])))
                    start += len(w["w"]) + 1
        self.word_marks = marks
        self.word_starts = [w["t"] for w in words] if marks else []
        # layout per turn is exactly 2 buffer lines (header, text); turn_at() relies on it
        if keep_scroll:
            GLib.idle_add(adj.set_value, pos)
        else:
            GLib.idle_add(adj.set_value, 0)

    def turn_at(self, x, y, part=None):
        """The turn under the pointer if it is over that turn's time (or, with part="name", its
        speaker name); returns the turn dict, or its index when part is given."""
        bx, by = self.text_view.window_to_buffer_coords(Gtk.TextWindowType.TEXT, int(x), int(y))
        ok, it = self.text_view.get_iter_at_location(bx, by)
        if not ok or not self.cur_data:
            return None
        on_name = any(it.has_tag(t) for t in self.spk_tags)
        if not (on_name if part == "name" else it.has_tag(self.tag_ts)):
            return None
        turn = it.get_line() // 2  # header line + one text line per turn
        turns = self.cur_data.get("turns", [])
        if not 0 <= turn < len(turns):
            return None
        return turn if part else turns[turn]

    def on_text_motion(self, view, event):
        t = self.turn_at(event.x, event.y)
        name = self.turn_at(event.x, event.y, "name")
        win = view.get_window(Gtk.TextWindowType.TEXT)
        if win:
            win.set_cursor(Gdk.Cursor.new_from_name(view.get_display(), "pointer")
                           if t or name is not None else None)
        return False

    def on_text_click(self, view, event):
        if event.button != 1 or view.get_buffer().get_has_selection():
            return False
        t = self.turn_at(event.x, event.y)
        if t:
            self.play_from(t["start"])
            return False
        word = self.word_at_pointer(event.x, event.y)
        if word is not None:
            self.play_from(max(0.0, self.cur_data["words"][word]["t"] - 0.15))
            return False
        turn = self.turn_at(event.x, event.y, "name")
        if turn is not None and self.can_fix_speakers():
            first, last = engine.turn_words(self.cur_data["words"])[turn]
            rect = Gdk.Rectangle()
            rect.x, rect.y, rect.width, rect.height = int(event.x), int(event.y), 1, 1
            self.speaker_picker(rect, first, last, "this passage")
        return False

    def word_at_pointer(self, x, y):
        """Index of the transcript word under the pointer, or None."""
        if not self.word_marks or not self.cur_data:
            return None
        bx, by = self.text_view.window_to_buffer_coords(Gtk.TextWindowType.TEXT, int(x), int(y))
        ok, it = self.text_view.get_iter_at_location(bx, by)
        if not ok or it.get_line() % 2 == 0:  # speaker header lines are not words
            return None
        off = it.get_offset()
        i = bisect.bisect_right([m[0] for m in self.word_marks], off) - 1
        if i >= 0 and self.word_marks[i][0] <= off <= self.word_marks[i][1]:
            return i
        return None

    def play_tick(self):
        """While a meeting is open: move the seek bar with the audio and light up the word being said."""
        if not self.player.pipe or self.page != "meeting":
            return True
        pos = self.player.position()
        playing = self.player.playing()
        if self._shown_playing != playing:
            self._shown_playing = playing
            self.set_play_icon(playing)  # also after the audio reaches the end
        if pos is None:
            return True
        if not self._dragging:
            self.seek.set_value(pos)
        self.update_position(pos)
        self.light_word(pos)
        return True

    def light_word(self, pos):
        if not self.word_marks:
            return
        words = self.cur_data["words"]
        i = bisect.bisect_right(self.word_starts, pos) - 1
        if i >= 0 and pos > words[i]["end"] + 1.5:
            i = -1  # a pause: nothing is being said
        if i == self.lit:
            return
        buf = self.text_view.get_buffer()
        was_visible = True
        if self.lit is not None and self.lit >= 0:
            a, b = self.word_marks[self.lit]
            buf.remove_tag(self.tag_now, buf.get_iter_at_offset(a), buf.get_iter_at_offset(b))
            was_visible = self.on_screen(buf.get_iter_at_offset(a))
        self.lit = i
        if i < 0:
            return
        a, b = self.word_marks[i]
        start = buf.get_iter_at_offset(a)
        buf.apply_tag(self.tag_now, start, buf.get_iter_at_offset(b))
        # follow along, unless you scrolled somewhere else to read
        if was_visible and not self.on_screen(start):
            self.text_view.scroll_to_iter(start, 0.1, True, 0.0, 0.3)

    def on_screen(self, it):
        loc = self.text_view.get_iter_location(it)
        vis = self.text_view.get_visible_rect()
        return vis.y <= loc.y and loc.y + loc.height <= vis.y + vis.height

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
        buf = self.text_view.get_buffer()
        sel = buf.get_selection_bounds()
        if not sel or not self.cur_data or not self.cur_data.get("words"):
            return None
        words = self.cur_data["words"]
        ranges = engine.turn_words(words)

        def word_at(it, end):
            return word_at_position(words, ranges, it.get_line(), it.get_line_offset(), end)

        first, last = word_at(sel[0], False), word_at(sel[1], True)
        if first is None or last is None or last < first:
            return None
        return first, last

    def on_text_menu(self, view, menu):
        span = self.selected_words()
        if not span or not isinstance(menu, Gtk.Menu):
            return
        n = span[1] - span[0] + 1
        item = Gtk.MenuItem(label=f"Who said these {n} word{'s' * (n != 1)}…")

        def pick(_i):
            if not self.can_fix_speakers():
                return
            buf = view.get_buffer()
            start = buf.get_selection_bounds()[0]
            loc = view.get_iter_location(start)
            x, y = view.buffer_to_window_coords(Gtk.TextWindowType.TEXT, loc.x, loc.y)
            rect = Gdk.Rectangle()
            rect.x, rect.y, rect.width, rect.height = x, y, max(loc.width, 1), loc.height
            self.speaker_picker(rect, span[0], span[1], f"these {n} words")

        item.connect("activate", pick)
        menu.append(Gtk.SeparatorMenuItem())
        menu.append(item)
        menu.show_all()

    def speaker_picker(self, rect, first, last, what):
        """Popover: give words first..last to someone already in the meeting or a new name."""
        data = self.cur_data
        order, who = display_names(data)
        now = {w["spk"] for w in data["words"][first:last + 1]}
        pop = Gtk.Popover(relative_to=self.text_view, pointing_to=rect)
        col = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4, margin=10)
        col.pack_start(label(f"Who said {what}?", "meta"), False, False, 0)
        words = data["words"]
        # most fixes give a trailing or leading bit to the person talking just before or after
        near = []
        for where, j in (("Same as before", first - 1), ("Same as after", last + 1)):
            if 0 <= j < len(words) and {words[j]["spk"]} != now and words[j]["spk"] not in [s for s, _ in near]:
                near.append((words[j]["spk"], where))
        for s, where in near:
            i = order.index(s)
            b = Gtk.Button()
            lbl = Gtk.Label(xalign=0)
            color = SPEAKER_COLORS[i % len(SPEAKER_COLORS)]
            lbl.set_markup(f"{where}: <span foreground='{color}'>●</span> <b>{GLib.markup_escape_text(who[i])}</b>")
            b.add(lbl)
            b.connect("clicked", lambda _b, s=s: (pop.popdown(), self.move_words(first, last, spk=s)))
            col.pack_start(b, False, False, 0)
        if near:
            col.pack_start(Gtk.Separator(), False, False, 4)
        for i, s in enumerate(order):
            if now == {s} or s in [n for n, _ in near]:
                continue
            b = Gtk.Button()
            lbl = Gtk.Label(xalign=0)
            color = SPEAKER_COLORS[i % len(SPEAKER_COLORS)]
            lbl.set_markup(f"<span foreground='{color}'>●</span> {GLib.markup_escape_text(who[i])}")
            b.add(lbl)
            b.get_style_context().add_class("flat")
            b.connect("clicked", lambda _b, s=s: (pop.popdown(), self.move_words(first, last, spk=s)))
            col.pack_start(b, False, False, 0)
        row = Gtk.Box(spacing=6)
        entry = Gtk.Entry(placeholder_text="Someone else…")
        entry.set_width_chars(20)
        known = Gtk.ListStore(str)
        for n in sorted(voicelib.names(), key=str.lower):
            known.append([n])
        entry.set_completion(Gtk.EntryCompletion(model=known, text_column=0, inline_completion=True))
        go = Gtk.Button(label="Move")

        def to_name(*_):
            name = entry.get_text().strip()
            if name:
                pop.popdown()
                self.move_words(first, last, name=name)

        entry.connect("activate", to_name)
        go.connect("clicked", to_name)
        row.pack_start(entry, True, True, 0)
        row.pack_start(go, False, False, 0)
        col.pack_start(row, False, False, 4)
        pop.add(col)
        col.show_all()
        pop.popup()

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

    def on_text_copy(self, view):
        if not view.get_buffer().get_has_selection():
            view.stop_emission_by_name("copy-clipboard")
            self.copy_transcript()

    # -- playback ---------------------------------------------------------
    def audio_path(self):
        return self.current / "audio.flac"

    def play_from(self, seconds):
        path = self.audio_path()
        if not path.exists():
            self.toast("This meeting has no audio file to play.")
            return
        if self.player.ok and self.player.load(path):
            self.player.seek(seconds)
            self.player.play()
            self.set_play_icon(True)
        else:
            subprocess.Popen(["xdg-open", str(path)])

    def toggle_play(self):
        if not self.player.pipe:
            self.play_from(self.seek.get_value())
            return
        if self.player.playing():
            self.player.pause()
            self.set_play_icon(False)
        else:
            self.player.play()
            self.set_play_icon(True)

    def set_play_icon(self, playing):
        name = "media-playback-pause-symbolic" if playing else "media-playback-start-symbolic"
        self.play_btn.set_image(Gtk.Image.new_from_icon_name(name, Gtk.IconSize.BUTTON))

    def on_seek(self, _scale, _scroll, value):
        self.lit = None if not self.word_marks else self.lit
        if self.player.pipe:
            self.player.seek(value)
        else:
            self.play_from(value)
        return False

    def update_position(self, pos):
        total = self.cur_meeting.seconds or 0
        self.pos_label.set_text(f"{clock(pos)} / {clock(total)}")

    # -- actions ----------------------------------------------------------
    def current_markdown(self):
        return export_markdown(self.loaded_title, self.cur_meeting.started, self.cur_data)

    def copy_transcript(self):
        if not self.cur_data:
            return
        clip = Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD)
        clip.set_text(self.current_markdown(), -1)
        clip.store()
        self.toast("Transcript copied.")


    def delete_meeting(self):
        folder, title = self.current, self.loaded_title
        dlg = Gtk.MessageDialog(transient_for=self.win, modal=True, message_type=Gtk.MessageType.WARNING,
                                text=f"Move “{title}” to the Trash?")
        dlg.format_secondary_text("The audio and transcript go to the Trash. You can restore them from there.")
        dlg.add_button("Cancel", Gtk.ResponseType.CANCEL)
        btn = dlg.add_button("Move to Trash", Gtk.ResponseType.OK)
        btn.get_style_context().add_class("destructive-action")
        ok = dlg.run() == Gtk.ResponseType.OK
        dlg.destroy()
        if not ok:
            return
        try:
            Gio.File.new_for_path(str(folder)).trash(None)
        except GLib.Error as exc:
            self.toast(f"Could not move it to the Trash: {exc.message}")
            return
        self.player.stop()
        self.current, self.cur_data = None, None
        self.list.unselect_all()
        self.show_page("home")
        self.refresh(sync=True)
        self.toast(f"Moved “{title}” to the Trash.")

    # -- errors -----------------------------------------------------------
    def show_error(self, folder):
        text = self.errors.get(folder)
        self.err_box.set_visible(bool(text))
        if text:
            self.err_title.set_text("The transcript could not be written. The audio is safe.")
            self.err_text.set_text(text + f"\n\nFull log: {folder / 'engine.log'}")
            reveal(self.err_box)

    def retry(self):
        folder = self.current
        data = self.cur_data
        if data:
            self.redo_speakers(folder)
        else:
            self.start_job(Job("finish", [str(folder)], folder, "Writing the transcript"))

    def redo_speakers(self, folder):
        people = str(self.people.get_value_as_int())  # as set when the button was pressed
        if self.cur_data and self.cur_data.get("edited") and folder == self.current:
            ask = Gtk.MessageDialog(transient_for=self.win, modal=True, message_type=Gtk.MessageType.QUESTION,
                                    buttons=Gtk.ButtonsType.OK_CANCEL,
                                    text="Redo speakers and lose your passage fixes?")
            ask.format_secondary_text("Passages you moved to another speaker will be sorted out again "
                                      "from the voices. Typed names are kept.")
            ok = ask.run() == Gtk.ResponseType.OK
            ask.destroy()
            if not ok:
                return
        self.start_job(Job("speakers", ["--respeak", str(folder), "--speakers", people], folder,
                           "Telling speakers apart"))

    def show_job_strip(self):
        j = self.job
        show = bool(j and self.page == "meeting" and (j.kind == "suggest" or
                                                      j.folder == self.current and j.kind in ("speakers", "finish")))
        self.job_strip.set_visible(show)
        if show:
            self.job_label.set_text(f"{j.stage}…")
            self.job_bar.set_fraction(j.frac)
            reveal(self.job_strip)

    # -- recording --------------------------------------------------------
    def toggle_record(self):
        if self.rec or self.demo:
            self.confirm_stop()
        else:
            self.start_recording()

    def confirm_stop(self):
        if self.rec and self.rec.samples / engine.RATE > 30:
            dlg = Gtk.MessageDialog(transient_for=self.win, modal=True, message_type=Gtk.MessageType.QUESTION,
                                    text="Stop recording and write the transcript?")
            dlg.add_button("Keep recording", Gtk.ResponseType.CANCEL)
            dlg.add_button("Stop and transcribe", Gtk.ResponseType.OK)
            ok = dlg.run() == Gtk.ResponseType.OK
            dlg.destroy()
            if not ok:
                return
        self.stop_recording()

    def start_recording(self):
        try:
            self.rec = Recording(self.online.get_active())
        except Exception as exc:
            self.rec = None
            self.toast(f"Could not start recording: {exc}")
            return
        self.preview_view.get_buffer().set_text("")
        self.pause_btn.set_active(False)
        self.work_job = None
        self.set_work_mode("live")
        self.refresh()
        self.show_page("work")
        self.list.unselect_all()
        threading.Thread(target=preview, args=(self.rec, self.append_preview), daemon=True).start()

    def on_pause(self, btn):
        if self.rec:
            self.rec.paused = btn.get_active()
            self.rec.last_sound = time.monotonic()
        btn.set_label("Resume" if btn.get_active() else "Pause")

    def stop_recording(self):
        if self.demo:
            self.demo = None
            self.show_page("home")
            return
        rec, self.rec = self.rec, None
        if not rec:
            return
        rec.stop()
        self.meter.set_value(0)
        self.update_header()
        job = Job("record", [str(rec.folder)], rec.folder, "Writing the transcript")
        self.work_job = job
        self.set_work_mode("progress", f"Meeting {time.strftime('%H:%M')}")
        self.start_job(job)
        self.refresh()
        self.show_page("work")

    def set_work_mode(self, mode, name=""):
        live = mode == "live"
        self.live_box.set_visible(live)
        self.prog_box.set_visible(not live)
        if live:
            self.work_title.set_text("Recording")
            self.live_box.show()
            self.live_box.show_all()
        else:
            self.work_title.set_text("Writing the transcript")
            reveal(self.prog_box)

    def append_preview(self, text):
        buf = self.preview_view.get_buffer()
        buf.insert(buf.get_end_iter(), text + "\n")
        self.preview_view.scroll_to_iter(buf.get_end_iter(), 0, False, 0, 0)

    def tick(self):
        self._ticks += 1
        r = self.rec
        if r:
            secs = r.samples / engine.RATE
            self.timer.set_text(clock(secs))
            self.meter.set_value(min(1.0, r.level * 12))
            self.rec_dot.set_opacity(1.0 if int(time.monotonic() * 2) % 2 == 0 and not r.paused else 0.35)
            if r.failed:
                msg = "The microphone stopped. Press Stop to save what was captured."
            elif r.paused:
                msg = "Paused."
            elif time.monotonic() - r.last_sound > 15:
                msg = "No sound for 15 seconds. Check the microphone."
            else:
                msg = "Recording. Keep the lid open. The text below is a rough live preview."
            self.work_status.set_text(msg)
        if self._ticks % 15 == 0:  # about every 3 s
            self.refresh()
        return True

    # -- engine jobs ------------------------------------------------------
    def start_job(self, job):
        self.queue.append(job)
        if job.folder:
            self.errors.pop(job.folder, None)
            self.show_error(job.folder) if job.folder == self.current else None
        self.pump()
        self.refresh()
        self.update_actions() if self.current else None
        self.show_job_strip()

    def pump(self):
        if self.job or not self.queue:
            return
        job = self.queue.pop(0)
        self.job = job
        job.snapshot = {p.name for p in self.notes.iterdir()} if job.kind == "import" else set()
        cmd = ["nice", *engine_command(), *job.args]
        if "--speakers" not in cmd:
            cmd += ["--speakers", str(self.people.get_value_as_int())]
        err = tempfile.TemporaryFile("w+")
        try:
            job.proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=err, text=True)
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
                        GLib.idle_add(self.on_progress, job, parts[1], float(parts[2]))
                    except ValueError:
                        pass
                elif parts[0] == "SUGGESTED" and len(parts) >= 3:
                    job.found.append((parts[1], [] if parts[2] == "-" else parts[2].split(", ")))
                elif parts[0] == "DONE" and len(parts) >= 2:
                    done = Path(parts[1])
            rc = job.proc.wait()
            err.seek(0)
            tail = "".join(err.readlines()[-40:]).strip()
            err.close()
            GLib.idle_add(self.finish_job, job, done if rc == 0 else None, tail, rc)

        threading.Thread(target=watch, daemon=True).start()

    def on_progress(self, job, stage, frac):
        job.stage, job.frac = stage, min(frac, 1.0)
        if job is self.work_job and self.page == "work":
            self.prog_stage.set_text(f"{stage}…  {int(job.frac * 100)}%")
            self.prog_bar.set_fraction(job.frac)
        if job.folder == self.current:
            self.show_job_strip()
        row = self.rows.get(job.folder) if job.folder else None
        if row:
            status, cls = self.status_of(row.m)
            row.update(row.m, status, cls)
        return False

    def finish_job(self, job, done, tail, rc=1):
        if self.job is job:
            self.job = None
        if job.kind == "suggest":
            if not job.cancelled:
                self.finish_suggest(job, done, tail)
                self.pump()  # start whatever queued behind it
            return False
        folder = done.parent if done else job.folder
        if job.cancelled:
            return False
        if folder and tail:
            try:
                (folder / "engine.log").write_text(tail + "\n")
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
        return False

    def pick_file(self):
        dlg = Gtk.FileChooserDialog(title="Choose a recording", transient_for=self.win,
                                    action=Gtk.FileChooserAction.OPEN)
        dlg.add_buttons("Cancel", Gtk.ResponseType.CANCEL, "Transcribe", Gtk.ResponseType.OK)
        path = dlg.get_filename() if dlg.run() == Gtk.ResponseType.OK else None
        dlg.destroy()
        if path:
            job = Job("import", ["--import", path], None, "Transcribing " + Path(path).name)
            self.work_job = job
            self.set_work_mode("progress")
            self.prog_stage.set_text(f"Preparing {Path(path).name}…")
            self.prog_bar.set_fraction(0)
            self.list.unselect_all()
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

    def finish_suggest(self, job, done, tail):
        self.show_job_strip()
        if job.cancelled:
            return False
        if not done:
            self.toast("Could not look for known voices: " + (tail.splitlines() or ["the engine stopped"])[-1])
            return False
        self.refresh(sync=True)
        hits = [(f, n) for f, n in job.found if n]
        if self.current and any(f == self.current.name for f, _ in hits) and self.page == "meeting":
            self.cur_data = read_data(self.current)  # new chips, without stopping playback
            self.fill_chips()
            self.fill_transcript(keep_scroll=True)
        total = sum(len(n) for _, n in hits)
        self.toast(f"Suggested {total} name{'s' * (total != 1)} in {len(hits)} meeting{'s' * (len(hits) != 1)}. "
                   "Look for ? on the speaker chips." if total else "No new voices recognised in any meeting.")
        return False

    def learn_voices(self, folder):
        """Teach the voice library this meeting's names, in the background."""
        log = open(folder / "learn.log", "a")
        subprocess.Popen(engine_command() + ["--learn", str(folder)], stdout=log, stderr=log)

    def show_voices(self):
        dlg = Gtk.Dialog(title="Voices", transient_for=self.win, modal=True)
        dlg.set_default_size(460, 380)
        area = dlg.get_content_area()
        area.set_spacing(8)
        area.set_border_width(12)
        intro = label("People you have named are recognised by voice in later meetings. Each name you "
                      "type or confirm teaches it a little more. Only voice prints are kept, never audio.",
                      wrap=True)
        area.pack_start(intro, False, False, 0)
        rows = Gtk.ListBox()
        rows.set_selection_mode(Gtk.SelectionMode.NONE)
        scroll = Gtk.ScrolledWindow()
        scroll.set_vexpand(True)
        scroll.add(rows)
        area.pack_start(scroll, True, True, 0)
        where = label("", "meta", wrap=True, selectable=True)
        area.pack_start(where, False, False, 0)

        def fill():
            for r in rows.get_children():
                rows.remove(r)
            folks = sorted(voicelib.people().values(), key=lambda p: -p["seconds"])
            if not folks:
                rows.add(label("Nobody yet. Click a speaker in a meeting and type their name.", "meta", wrap=True))
            for p in folks:
                line = Gtk.Box(spacing=8, margin=6)
                n = len(p["samples"])
                line.pack_start(label(p["name"]), True, True, 0)
                line.pack_start(label(f"{n} meeting{'s' * (n != 1)}, {clock(p['seconds'])} of speech", "meta"),
                                False, False, 0)
                gone = Gtk.Button(label="Forget")
                gone.set_tooltip_text("Delete this person's voice prints from the library")

                def forget(_b, name=p["name"]):
                    voicelib.forget(name)
                    fill()

                gone.connect("clicked", forget)
                line.pack_start(gone, False, False, 0)
                rows.add(line)
            where.set_text(f"Library folder: {voicelib.library_dir()}\nPut it in a synced folder "
                           "(OneDrive, Syncthing) to use the same voices on another computer.")
            rows.show_all()

        def move(_b):
            pick = Gtk.FileChooserDialog(title="Keep the voice library in…", transient_for=dlg,
                                         action=Gtk.FileChooserAction.SELECT_FOLDER)
            pick.add_buttons("Cancel", Gtk.ResponseType.CANCEL, "Use this folder", Gtk.ResponseType.OK)
            if pick.run() == Gtk.ResponseType.OK:
                voicelib.set_library_dir(pick.get_filename())
            pick.destroy()
            fill()

        buttons = Gtk.Box(spacing=6)
        for text, fn in (("Use another folder…", move),
                         ("Open folder", lambda _b: (voicelib.library_dir().mkdir(parents=True, exist_ok=True),
                                                    subprocess.Popen(["xdg-open", str(voicelib.library_dir())])))):
            b = Gtk.Button(label=text)
            b.connect("clicked", fn)
            buttons.pack_start(b, False, False, 0)
        area.pack_start(buttons, False, False, 0)
        dlg.add_button("Close", Gtk.ResponseType.CLOSE)
        fill()
        area.show_all()
        dlg.run()
        dlg.destroy()

    def open_notes(self):
        subprocess.Popen(["xdg-open", str(self.notes)])

    def about(self):
        dlg = Gtk.AboutDialog(transient_for=self.win, modal=True, program_name="Meeting Recorder",
                              comments="Record a meeting, get a transcript. Everything stays on this laptop.",
                              logo_icon_name="audio-input-microphone")
        dlg.run()
        dlg.destroy()

    # -- window plumbing --------------------------------------------------
    def focus_search(self):
        self.search.grab_focus()

    def key_copy(self):
        """Ctrl+C anywhere in the meeting view (outside a text field) copies the transcript."""
        focus = self.win.get_focus() if self.win else None
        if self.page != "meeting" or isinstance(focus, Gtk.Editable):
            return False
        if focus is self.text_view and self.text_view.get_buffer().get_has_selection():
            return False
        self.copy_transcript()
        return True

    def can_close(self):
        """True when the window may close. Asks first if work is in flight."""
        if self.rec:
            dlg = Gtk.MessageDialog(transient_for=self.win, modal=True, message_type=Gtk.MessageType.WARNING,
                                    text="A recording is running")
            dlg.format_secondary_text("Stop it and write the transcript before closing?")
            dlg.add_button("Keep recording", Gtk.ResponseType.CANCEL)
            dlg.add_button("Stop and transcribe", Gtk.ResponseType.OK)
            ok = dlg.run() == Gtk.ResponseType.OK
            dlg.destroy()
            if ok:
                self.stop_recording()
            return False  # either way stay open; closing right after Stop would cancel the job
        if self.job or self.queue:
            dlg = Gtk.MessageDialog(transient_for=self.win, modal=True, message_type=Gtk.MessageType.QUESTION,
                                    text="A transcript is still being written")
            dlg.format_secondary_text("If you close now it will show as Unfinished, and you can finish it "
                                      "later from the library.")
            dlg.add_button("Keep waiting", Gtk.ResponseType.CANCEL)
            dlg.add_button("Close anyway", Gtk.ResponseType.OK)
            ok = dlg.run() == Gtk.ResponseType.OK
            dlg.destroy()
            if not ok:
                return False
            for j in [self.job, *self.queue]:
                if j:
                    j.cancelled = True
            if self.job and self.job.proc:
                self.job.proc.terminate()
            self.queue.clear()
        self.player.stop()
        return True

    def demo_recording(self):
        """Debug only: show the recording page with fake numbers."""
        self.demo = Path("demo")
        self.set_work_mode("live")
        self.timer.set_text("23:41")
        self.meter.set_value(0.42)
        self.work_status.set_text("Recording. Keep the lid open. The text below is a rough live preview.")
        buf = self.preview_view.get_buffer()
        buf.set_text("\n".join([
            "So the first item is the spring schedule and where we put the new cohort.",
            "Medical back office keeps Monday through Friday, eight to noon.",
            "Can we get a count of open desks before the leads follow-up goes out?",
            "I'll pull the numbers from the report this afternoon."]))
        self.show_page("work")


class AppWindow(Gtk.ApplicationWindow):
    def __init__(self, app):
        super().__init__(application=app, title="Meeting Recorder")
        self.state = load_state()
        self.set_default_size(int(self.state.get("w", 1100)), int(self.state.get("h", 720)))
        if self.state.get("max"):
            self.maximize()
        self.view = MainView(self, self.state)
        self.set_titlebar(self.view.header)
        self.add(self.view)
        self.connect("delete-event", self.on_delete)
        self.connect("key-press-event", self.on_key)
        self.connect("map", lambda *_: self.view.refresh())
        self.show_all()
        self.view.refresh()

    def on_key(self, _w, ev):
        ctrl = ev.state & Gdk.ModifierType.CONTROL_MASK
        key = Gdk.keyval_name(ev.keyval) or ""
        if ctrl and key.lower() == "f":
            self.view.focus_search()
            return True
        if ctrl and key.lower() == "r":
            self.view.toggle_record()
            return True
        if ctrl and key.lower() == "c":
            return self.view.key_copy()
        return False

    def on_delete(self, *_):
        if not self.view.can_close():
            return True
        w, h = self.get_size()
        save_state({"w": w, "h": h, "max": self.is_maximized(), "pane": self.view.get_position()})
        return False


class Application(Gtk.Application):
    def __init__(self, flags):
        super().__init__(application_id=APP_ID, flags=flags)
        self.window = None

    def do_activate(self):
        if not self.window:
            self.window = AppWindow(self)
        self.window.present()


def screenshot(path, select, search, demo, delay=900):
    """Debug: build the window offscreen, apply the requested view, write a PNG, exit."""
    state = {"w": 1100, "h": 720, "pane": 340}
    view = MainView(None, state)
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
    hb_wrap = Gtk.Box()
    hb_wrap.pack_start(view.header, True, True, 0)
    view.header.set_show_close_button(False)
    box.pack_start(hb_wrap, False, False, 0)
    box.pack_start(view, True, True, 0)
    off = Gtk.OffscreenWindow()
    off.set_size_request(1100, 720)
    off.add(box)
    off.show_all()
    view.refresh(sync=True)
    if search:
        view.search.set_text(search)
    if demo:
        view.demo_recording()
        view.update_header()
    elif select is not None:
        rows = [r for r in view.list.get_children() if r.matched]
        if 0 <= select < len(rows):
            view.list.select_row(rows[select])

    def snap():
        if os.environ.get("MEETING_DEBUG"):
            for n, w in (("off", off), ("view", view), ("bar", view.player_bar), ("text", view.text_scroll), ("stack", view.stack)):
                print(n, w.get_allocation().width, w.get_allocation().height, w.get_visible())
        pix = off.get_pixbuf()
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        pix.savev(path, "png", [], [])
        Gtk.main_quit()
        return False

    GLib.timeout_add(delay, snap)
    Gtk.main()


def main():
    ap = argparse.ArgumentParser(description="Meeting Recorder")
    ap.add_argument("--screenshot", metavar="PATH")
    ap.add_argument("--select", type=int)
    ap.add_argument("--search")
    ap.add_argument("--demo-recording", action="store_true")
    args = ap.parse_args()
    NOTES.mkdir(parents=True, exist_ok=True)
    css = Gtk.CssProvider()
    css.load_from_data(CSS.encode())
    Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
    settings = Gtk.Settings.get_default()
    settings.set_property("gtk-theme-name", "Adwaita")  # one light look, whatever the desktop theme is
    settings.set_property("gtk-application-prefer-dark-theme", False)
    if args.screenshot:
        screenshot(args.screenshot, args.select, args.search, args.demo_recording)
        return
    GLib.set_prgname("meeting-recorder")
    flags = Gio.ApplicationFlags.NON_UNIQUE if os.environ.get("MEETING_NON_UNIQUE") else Gio.ApplicationFlags.FLAGS_NONE
    sys.exit(Application(flags).run([sys.argv[0]]))


if __name__ == "__main__":
    main()
