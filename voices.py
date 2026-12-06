"""Voice library: people you have named, remembered by voice prints, shared between your computers.

The library is a folder (default ~/.local/share/meeting-recorder/voices; set "voices_dir" in
~/.config/meeting-recorder/settings.json or MEETING_VOICES to put it in a synced folder):

    <library>/<person>/person.json        {"name": "Jordan Lee"}
    <library>/<person>/<meeting>.json     that person's voice prints from one meeting

A person is everything in their folder. Each meeting file is written for one meeting only, so
copying or syncing folders between computers merges them without conflicts. The files hold
voice prints (192 numbers per stretch of speech) and times into the meeting, never audio.

Only names you typed or confirmed are learned. Names the library suggests are kept apart
("guessed" in transcript.json) until you confirm them.
"""
import json
import os
import re
import shutil
import socket
from datetime import datetime
from pathlib import Path

import numpy as np
from scipy.optimize import linear_sum_assignment

import portable

SETTINGS = portable.config_dir() / "settings.json"
DEFAULT_DIR = portable.data_dir() / "voices"
MODEL = "titanet-large"   # prints from another voice model are not comparable and are ignored
PRINTS_FILE = "voiceprints.npz"

# Chosen on AMI far-field (4 groups x 4 meetings) and ICSI (2 meetings, 7 shared people + 2 new),
# 2026-12-04: anywhere from 0.55 to 0.65 named 46 voices with 0 wrong and no stranger named;
# 0.50 named two strangers.
MATCH = 0.62        # a voice must be at least this close to someone's prints to get their name
MARGIN = 0.05       # ...and this much closer than to the next person
# Live names while recording: one stretch of speech (a pause to the next, up to 15 s) against the
# library. Measured on the author's 8 named meetings, each scored without its own samples (10,458
# stretches): stretches of 1 s or more get a name 57% of the time and agree
# with the final transcript 99.5% (17 wrong of 3,440); voices the library did not know got a name 4
# times in 1,047.
LIVE_MATCH = 0.55
LIVE_MARGIN = 0.10
LIVE_LEAST = 1.0  # seconds
LEAST_SPEECH = 15.0  # seconds; quieter voices are not named automatically
KEEP = 24           # prints kept per person per meeting (longest stretches of speech)
MIN_RUN = 1.0       # seconds; shorter stretches give unreliable prints


def library_dir():
    env = os.environ.get("MEETING_VOICES")
    if env:
        return Path(env).expanduser()
    try:
        chosen = json.loads(SETTINGS.read_text(encoding="utf-8")).get("voices_dir")
        if chosen:
            return Path(chosen).expanduser()
    except (OSError, ValueError):
        pass
    return DEFAULT_DIR


def set_library_dir(path):
    """Use another folder (for example a synced one); merges what is already there."""
    old, new = library_dir(), Path(path).expanduser()
    new.mkdir(parents=True, exist_ok=True)
    if old.exists() and old.resolve() != new.resolve():
        for f in old.glob("*/*.json"):
            dest = new / f.parent.name / f.name
            if not dest.exists():
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(f, dest)
    try:
        settings = json.loads(SETTINGS.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        settings = {}
    settings["voices_dir"] = str(new)
    SETTINGS.parent.mkdir(parents=True, exist_ok=True)
    SETTINGS.write_text(json.dumps(settings, indent=1), encoding="utf-8")
    return new


def key_of(name):
    """Folder name for a person: case and spacing do not make a different person."""
    return re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-") or "unnamed"


def _write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".partial")
    tmp.write_text(json.dumps(data), encoding="utf-8")
    tmp.replace(path)


def _unit(v):
    v = np.asarray(v, dtype=np.float32)
    return v / (np.linalg.norm(v, axis=-1, keepdims=True) + 1e-9)


# ---------------------------------------------------------------- reading the library

def people(lib=None):
    """{key: {"name", "samples": [meeting files], "seconds"}} for every person in the library."""
    lib = Path(lib) if lib else library_dir()
    out = {}
    if not lib.exists():
        return out
    for folder in sorted(p for p in lib.iterdir() if p.is_dir()):
        samples = []
        for f in sorted(folder.glob("*.json")):
            if f.name == "person.json":
                continue
            try:
                s = json.loads(f.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue  # half-synced file: ignore until it is complete
            if s.get("model") == MODEL and s.get("center"):
                samples.append(s)
        try:
            name = json.loads((folder / "person.json").read_text(encoding="utf-8"))["name"]
        except (OSError, ValueError, KeyError):
            name = samples[0]["name"] if samples else folder.name
        if samples:
            out[folder.name] = {"name": name, "samples": samples,
                                "seconds": sum(s.get("seconds", 0) for s in samples)}
    return out


def forget(name, lib=None):
    """Delete everything the library knows about this person."""
    folder = (Path(lib) if lib else library_dir()) / key_of(name)
    if folder.exists():
        shutil.rmtree(folder)
        return True
    return False


def names(lib=None):
    return [p["name"] for p in people(lib).values()]


# ---------------------------------------------------------------- one meeting's prints

def save_prints(folder, prints, spans):
    np.savez_compressed(Path(folder) / PRINTS_FILE, prints=np.asarray(prints, np.float16),
                        spans=np.asarray(spans, np.float32), model=MODEL)


def load_prints(folder):
    try:
        z = np.load(Path(folder) / PRINTS_FILE)
    except (OSError, ValueError):
        return None
    if str(z["model"]) != MODEL:
        return None
    return _unit(z["prints"].astype(np.float32)), z["spans"].astype(np.float32)


def runs_by_speaker(words, spans):
    """Which speaker each stretch belongs to: the one with most of its words (-1 if none)."""
    t = np.array([(w["t"] + w["end"]) / 2 for w in words]) if words else np.zeros(0)
    who = np.array([w.get("spk", -1) for w in words]) if words else np.zeros(0, int)
    out = np.full(len(spans), -1)
    for i, (a, b) in enumerate(spans):
        lo, hi = np.searchsorted(t, [a, b])
        if hi > lo:
            vals, counts = np.unique(who[lo:hi], return_counts=True)
            out[i] = vals[counts.argmax()]
    return out


def voices_in(words, prints, spans):
    """{speaker: (center, seconds of speech, indexes of its runs)} for one meeting."""
    owner = runs_by_speaker(words, spans)
    secs = spans[:, 1] - spans[:, 0]
    out = {}
    for s in np.unique(owner[owner >= 0]):
        idx = np.flatnonzero((owner == s) & (secs >= MIN_RUN))
        if len(idx) == 0:
            idx = np.flatnonzero(owner == s)
        center = _unit((prints[idx] * secs[idx, None]).sum(0))
        out[int(s)] = (center, float(secs[owner == s].sum()), idx)
    return out


# ---------------------------------------------------------------- recognising

def person_score(center, person):
    """How close a voice is to a person: mean of its two best matches with their meetings."""
    sims = np.sort([float(center @ _unit(s["center"])) for s in person["samples"]])[::-1]
    return float(sims[:2].mean())


STAFF_FILE = "staff-names.json"


def staff_names(lib=None):
    """Colleagues' full names (for spelling names heard in introductions), from staff-names.json in
    the library folder, so it syncs with the voices. Empty when there is no list."""
    path = (Path(lib) if lib else library_dir()) / STAFF_FILE
    try:
        return [n for n in json.loads(path.read_text(encoding="utf-8")).get("names", []) if len(n.split()) >= 2]
    except (OSError, ValueError, AttributeError):
        return []


def save_staff_names(names, source, lib=None):
    path = (Path(lib) if lib else library_dir()) / STAFF_FILE
    path.parent.mkdir(parents=True, exist_ok=True)
    _write(path, {"source": source, "saved": datetime.now().isoformat(timespec="seconds"),
                  "names": sorted({n.strip() for n in names if len(n.split()) >= 2}, key=str.lower)})


NAME_HEADERS = ("full name", "name", "display name", "participant name", "attendee name",
                "name (original name)", "user name")


def decode_text(data):
    """A names file's text: UTF-16 with a byte-order mark (Teams attendance reports), else UTF-8."""
    if data[:2] in (b"\xff\xfe", b"\xfe\xff"):
        return data.decode("utf-16")
    return data.decode("utf-8-sig", errors="replace")


def _clean_name(cell):
    cell = re.sub(r"<[^>]*>|\([^)]*\)|\[[^\]]*\]", " ", cell)  # emails in <>, "(Guest)", "[External]"
    cell = " ".join(cell.replace('"', " ").split())
    if not cell or "@" in cell or len(cell) > 60 or not any(c.isalpha() for c in cell):
        return None
    return cell if len(cell.split()) >= 2 else None


def parse_names(text, csv_like=False):
    """Full names from a participant list: a plain list (one name per line, or several separated by
    commas), or a CSV/TSV with a name column (Teams and Zoom attendance reports, a class or staff
    roster; "First name" + "Last name" columns are joined). Names of one word, emails and blanks are
    left out. csv_like: treat commas as columns (a .csv file); tabs always separate columns."""
    import csv
    import io
    lines = text.splitlines()
    tabs = any("\t" in l for l in lines)
    rows = list(csv.reader(io.StringIO(text), delimiter="\t")) if tabs else (
        list(csv.reader(io.StringIO(text))) if csv_like else None)
    out = []
    if rows is not None:
        col = first = last = None
        headed = False
        for row in rows:
            cells = [c.strip() for c in row]
            low = [c.lower() for c in cells]
            if not any(cells):  # a blank line ends a section (Teams reports have several)
                col = first = last = None
                continue
            if any(c in NAME_HEADERS for c in low) or ("first name" in low and "last name" in low):
                headed = True
                col = next((low.index(h) for h in NAME_HEADERS if h in low), None)
                first = low.index("first name") if "first name" in low else None
                last = low.index("last name") if "last name" in low else None
                continue
            if col is None and first is None:
                continue
            if col is not None and col < len(cells) and cells[col]:
                out.append(cells[col])
            elif first is not None and last is not None and max(first, last) < len(cells):
                out.append(f"{cells[first]} {cells[last]}")
        if not headed:  # no header: the first cell of each row
            out = [row[0] for row in rows if row]
    else:
        for line in lines:
            parts = [p for p in line.split(",")]
            if len(parts) > 1 and all(len(p.split()) >= 2 for p in parts):
                out.extend(parts)
            else:
                out.append(line)
    seen, names = set(), []
    for n in out:
        n = _clean_name(n)
        if n and n.lower() not in seen:
            seen.add(n.lower())
            names.append(n)
    return names


def add_staff_names(names, source, lib=None):
    """Add names to the list (an imported participant list); returns how many were new."""
    have = staff_names(lib)
    known = {n.lower() for n in have}
    new = [n for n in names if n.lower() not in known]
    save_staff_names(have + new, source, lib)
    return len(new)


class LiveNames:
    """Names for single stretches of speech while a meeting is being recorded.

    Only a clear match gets a name; anyone else stays unnamed (the final transcript sorts them out)."""

    def __init__(self, lib=None):
        self.people = [(p["name"], np.stack([_unit(s["center"]) for s in p["samples"]]))
                       for p in people(lib).values()]

    def __bool__(self):
        return bool(self.people)

    def name(self, voice_print, seconds):
        if seconds < LIVE_LEAST or not self.people:
            return None
        x = _unit(voice_print)
        ranked = sorted(((float(np.sort(c @ x)[::-1][:2].mean()), n) for n, c in self.people), reverse=True)
        best, name = ranked[0]
        runner_up = ranked[1][0] if len(ranked) > 1 else -1.0
        return name if best >= LIVE_MATCH and best - runner_up >= LIVE_MARGIN else None


def recognize(voices, skip_names=(), lib=None, match=MATCH, margin=MARGIN, least=LEAST_SPEECH):
    """{speaker: (name, score)} for voices that clearly belong to someone in the library.

    voices: {speaker: (center, seconds, ...)}. Each person gets at most one voice, and only voices
    with enough speech are named. skip_names: people already named in this meeting.
    """
    known = [p for p in people(lib).values() if p["name"] not in set(skip_names)]
    spk = [s for s, v in voices.items() if v[1] >= least]
    if not known or not spk:
        return {}
    score = np.array([[person_score(voices[s][0], p) for p in known] for s in spk])
    rows, cols = linear_sum_assignment(-score)
    out = {}
    for r, c in zip(rows, cols):
        others = np.delete(score[r], c)
        runner_up = others.max() if len(others) else -1.0
        if score[r, c] >= match and score[r, c] - runner_up >= margin:
            out[spk[r]] = (known[c]["name"], round(float(score[r, c]), 3))
    return out


# ---------------------------------------------------------------- learning

def learn(folder, data, lib=None, computer=None):
    """Bring the library in line with this meeting's names: add or update everyone you named or
    confirmed, and drop this meeting from anyone no longer named in it. Returns names learned."""
    lib = Path(lib) if lib else library_dir()
    folder = Path(folder)
    got = load_prints(folder)
    meeting = folder.name
    guessed = data.get("guessed", {})
    named = {int(s): n.strip() for s, n in data.get("names", {}).items()
             if n and n.strip() and s not in guessed}
    learned = []
    if got is not None and named:
        prints, spans = got
        voices = voices_in(data.get("words", []), prints, spans)
        secs = spans[:, 1] - spans[:, 0]
        by_name = {}
        for spk, name in named.items():
            if spk in voices:
                by_name.setdefault(name, []).append(spk)  # one person split over two speakers
        for name, group in by_name.items():
            idx = np.concatenate([voices[s][2] for s in group])
            seconds = sum(voices[s][1] for s in group)
            long = idx[secs[idx] >= MIN_RUN] if (secs[idx] >= MIN_RUN).any() else idx
            center = _unit((prints[long] * secs[long, None]).sum(0))
            keep = idx[np.argsort(-secs[idx], kind="stable")][:KEEP]
            person = lib / key_of(name)
            if not (person / "person.json").exists():
                _write(person / "person.json", {"name": name})
            _write(person / f"{meeting}.json", {
                "version": 1, "name": name, "meeting": meeting, "title": data.get("title", ""),
                "model": MODEL, "seconds": round(seconds, 1), "runs": int(len(idx)),
                "center": np.round(center, 5).tolist(),
                "prints": np.round(prints[keep], 4).tolist(),
                "spans": np.round(spans[keep], 2).tolist(),
                "saved": datetime.now().isoformat(timespec="seconds"),
                "computer": computer or socket.gethostname(),
            })
            learned.append(name)
    current = {key_of(n) for n in learned}
    if lib.exists():
        for f in lib.glob(f"*/{meeting}.json"):
            if f.parent.name not in current:
                f.unlink()
                if not any(p for p in f.parent.glob("*.json") if p.name != "person.json"):
                    shutil.rmtree(f.parent, ignore_errors=True)
    return learned
