"""The meeting library: listing past recordings, search, and text export. No GTK in here.

Listing reads only small metadata: it stats a few files per folder and parses
transcript.json once per change (cached by mtime). It never decodes audio.
"""
import hashlib
import json
import os
import re
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path

import tidy
from portable import cache_dir as default_cache_dir, day, hour12, long_date, short_date

PCM_BYTES_PER_SECOND = 16000 * 2
# An unnamed voice with less speech than this is a brief voice (a cough, a scrap the grouping could not
# place), not a person: a 2-person meeting shows "2 people · 3 brief voices", not "5 people".
BRIEF_SECONDS = 30


def talk_seconds(data):
    talk = {}
    for t in data.get("turns", []):
        talk[t["spk"]] = talk.get(t["spk"], 0.0) + (t["end"] - t["start"])
    return talk


def is_brief(data, spk, talk=None):
    talk = talk_seconds(data) if talk is None else talk
    return not data.get("names", {}).get(str(spk)) and talk.get(spk, 0.0) < BRIEF_SECONDS


def people_of(data):
    """(people, brief voices) for the list and the meeting's summary line."""
    talk = talk_seconds(data)
    brief = sum(1 for s in talk if is_brief(data, s, talk))
    return len(talk) - brief, brief


def people_text(people, brief):
    parts = [f"{people} {'person' if people == 1 else 'people'}"] if people else []
    if brief:
        parts.append(f"{brief} brief {'voice' if brief == 1 else 'voices'}")
    return " · ".join(parts)


def clock(t):
    h, rest = divmod(int(t), 3600)
    m, s = divmod(rest, 60)
    return f"{h}:{m:02d}:{s:02d}" if h else f"{m}:{s:02d}"


@dataclass
class Meeting:
    folder: Path
    started: datetime
    title: str
    seconds: float | None = None
    speakers: int | None = None
    brief: int = 0  # unnamed voices with under BRIEF_SECONDS of speech, not counted in speakers
    ready: bool = False  # has transcript.json
    has_audio: bool = False  # audio.flac present
    names: list = field(default_factory=list)  # display names, order of first appearance
    sig: tuple = ()

    @property
    def name(self):
        return self.folder.name

    @property
    def length(self):
        return clock(self.seconds) if self.seconds is not None else ""


def _stat(path):
    try:
        st = path.stat()
        return (st.st_mtime_ns, st.st_size)
    except OSError:
        return None


def parse_started(folder):
    try:  # imported recordings keep the meeting's own time here; the folder is named for the import
        return datetime.fromisoformat(json.loads((folder / "meeting.json").read_text(encoding="utf-8"))["started"])
    except (OSError, ValueError, KeyError, TypeError):
        pass
    try:
        return datetime.strptime(folder.name[:17], "%Y-%m-%d_%H%M%S")
    except ValueError:
        try:
            return datetime.fromtimestamp(folder.stat().st_mtime)
        except OSError:
            return datetime.now()


def default_title(folder, started):
    """'Meeting Dec 3, 8:22 PM'; an imported file uses its file name instead."""
    suffix = folder.name[18:]
    if suffix:
        return suffix.replace("-", " ").replace("_", " ").strip() or "Imported recording"
    return f"Meeting {short_date(started, year=False)}, {hour12(started)}"


def display_names(data):
    """Speaker names in order of first appearance, matching engine.render() numbering."""
    order = []
    for t in data.get("turns", []):
        if t["spk"] not in order:
            order.append(t["spk"])
    names = data.get("names", {})
    return order, [names.get(str(s)) or f"Speaker {i + 1}" for i, s in enumerate(order)]


class Library:
    def __init__(self, notes, cache_dir=None):
        self.notes = Path(notes)
        self._cache = {}
        base = Path(cache_dir) if cache_dir else default_cache_dir()
        tag = hashlib.md5(str(self.notes).encode()).hexdigest()[:8]
        self._disk = base / f"library-{tag}.json"
        self._disk_state = None
        self._load_disk()

    # A small on-disk copy of the metadata keeps the first listing instant even when
    # every transcript.json is megabytes. Entries are validated by the same file stats.
    def _load_disk(self):
        try:
            raw = json.loads(self._disk.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return
        for name, e in raw.items():
            try:
                folder = self.notes / name
                m = Meeting(folder, parse_started(folder), e["title"], e["seconds"], e["speakers"], e["ready"],
                            e["has_audio"], e["names"], tuple(tuple(x) if x else None for x in e["sig"]))
                m.brief = e["brief"]  # older caches lack it: KeyError, so the entry is read again
                self._cache[folder] = m
            except (KeyError, TypeError):
                continue

    def _save_disk(self):
        data = {m.folder.name: {"title": m.title, "seconds": m.seconds, "speakers": m.speakers, "ready": m.ready,
                                "has_audio": m.has_audio, "names": m.names, "brief": m.brief,
                                "sig": [list(x) if x else None for x in m.sig]}
                for m in self._cache.values()}
        if data == self._disk_state:
            return
        try:
            self._disk.parent.mkdir(parents=True, exist_ok=True)
            tmp = self._disk.with_suffix(".tmp")
            tmp.write_text(json.dumps(data), encoding="utf-8")
            os.replace(tmp, self._disk)
            self._disk_state = data
        except OSError:
            pass

    def scan(self, extra=()):
        """Return every meeting folder, newest first. Safe to call from a worker thread."""
        found = []
        try:
            entries = [p for p in self.notes.iterdir() if p.is_dir() and not p.name.startswith(".")]
        except OSError:
            return []
        for folder in entries:
            m = self._meeting(folder, folder.name in extra)
            if m:
                found.append(m)
        found.sort(key=lambda m: m.started, reverse=True)
        seen = {m.folder for m in found}
        for gone in [k for k in self._cache if k not in seen]:
            del self._cache[gone]
        self._save_disk()
        return found

    def _meeting(self, folder, force):
        tj, flac = folder / "transcript.json", folder / "audio.flac"
        if not flac.exists() and (folder / "audio.wav").exists():  # recorded by the Flutter or iPad app
            flac = folder / "audio.wav"
        mic, comp = folder / "mic.pcm", folder / "computer.pcm"
        sig = (_stat(tj), _stat(flac), _stat(mic), _stat(comp))
        if not any(sig) and not force:
            return None
        cached = self._cache.get(folder)
        if cached and cached.sig == sig:
            return cached
        started = parse_started(folder)
        m = Meeting(folder, started, default_title(folder, started), sig=sig,
                    ready=sig[0] is not None, has_audio=sig[1] is not None)
        if m.ready:
            try:
                data = json.loads(tj.read_text(encoding="utf-8"))
                order, names = display_names(data)
                m.seconds = float(data.get("seconds") or 0)
                m.speakers, m.brief = people_of(data)
                m.names = names
                if str(data.get("title") or "").strip():
                    m.title = data["title"].strip()
            except (OSError, ValueError, KeyError, TypeError):
                m.ready = False  # unreadable json: treat as unfinished so it can be redone
        if not m.ready:
            sizes = [s[1] for s in sig[2:] if s]
            if sizes:
                m.seconds = max(sizes) / PCM_BYTES_PER_SECOND
            elif sig[1]:
                try:
                    import soundfile as sf

                    m.seconds = sf.info(str(flac)).duration  # header only, no decoding
                except Exception:
                    m.seconds = None
        self._cache[folder] = m
        return m


class SearchIndex:
    """Lowercased transcript.md text, loaded lazily and cached by mtime."""

    def __init__(self):
        self._text = {}

    def text(self, meeting):
        path = meeting.folder / "transcript.md"
        st = _stat(path)
        if st is None:
            return ""
        hit = self._text.get(meeting.folder)
        if hit and hit[0] == st:
            return hit[1]
        try:
            body = path.read_text(errors="replace").lower()
        except OSError:
            body = ""
        self._text[meeting.folder] = (st, body)
        return body

    def match(self, meeting, query):
        """Return (matched, snippet). Every word in the query must appear somewhere."""
        words = query.lower().split()
        if not words:
            return True, ""
        head = " ".join([meeting.title, meeting.name, " ".join(meeting.names), date_words(meeting.started)]).lower()
        body = None
        for w in words:
            if w in head:
                continue
            if body is None:
                body = self.text(meeting)
            if w not in body:
                return False, ""
        snippet = ""
        if body is None:
            return True, ""
        i = body.find(words[0]) if words[0] in body else -1
        if i >= 0:
            raw = (meeting.folder / "transcript.md").read_text(errors="replace")
            lo, hi = max(0, i - 40), min(len(raw), i + 90)
            snippet = ("…" if lo else "") + re.sub(r"\s+", " ", raw[lo:hi]).strip() + ("…" if hi < len(raw) else "")
        return True, snippet


def date_words(d):
    return f"{d.strftime('%Y-%m-%d %A %B %b')} {day(d)} {d.year} {hour12(d)}"


def group_of(started, now=None):
    now = now or datetime.now()
    days = (now.date() - started.date()).days
    if days <= 0:
        return 0, "Today"
    if days < 7:
        return 1, "This week"
    return 2, "Earlier"


def when_text(started, now=None):
    now = now or datetime.now()
    days = (now.date() - started.date()).days
    t = hour12(started)
    if days == 0:
        return f"Today, {t}"
    if days == 1:
        return f"Yesterday, {t}"
    if days < 7:
        return started.strftime("%A, ") + t
    return f"{short_date(started, year=started.year != now.year)}, {t}"


def read_data(folder):
    return json.loads((folder / "transcript.json").read_text(encoding="utf-8"))


def write_data(folder, data):
    """Atomic write so a crash or a concurrent engine read never sees half a file."""
    tmp = folder / "transcript.json.ui-partial"
    tmp.write_text(json.dumps(data, indent=1), encoding="utf-8")
    os.replace(tmp, folder / "transcript.json")


def body_markdown(data):
    """The transcript with names, same shape as engine.render() minus its heading."""
    order, who = display_names(data)
    name_of = dict(zip(order, who))
    lines = []
    turns = data.get("turns", [])
    for t, how in zip(turns, tidy.layout(turns)):
        if how == "aside":  # a short reply shown inside the passage it answers (tidy.py)
            lines[-2] += f" [{name_of[t['spk']]}: {t['text']}]"
        elif how == "continue":
            lines[-2] += " " + t["text"]
        else:
            lines += [f"**{name_of[t['spk']]}** ({clock(t['start'])})", t["text"], ""]
    if not lines:
        lines = ["No speech was recognised.", ""]
    return "\n".join(lines)


def export_markdown(title, started, data):
    """Header plus transcript, used for Copy transcript."""
    order, who = display_names(data)
    shown = ", ".join(who[:12]) + (f" and {len(who) - 12} more" if len(who) > 12 else "")
    date = f"{long_date(started)}, {hour12(started)}"
    return f"# {title}\n{date}, {clock(data.get('seconds') or 0)}, speakers: {shown or 'none'}\n\n" + body_markdown(data)
