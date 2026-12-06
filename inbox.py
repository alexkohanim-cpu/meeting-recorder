"""Bring recordings from the iPad (or any other recorder) into the meeting library and transcribe them.

The iPad app saves each recording as a folder holding audio.wav (16 kHz mono) and meeting.json
(title, start time, length, finished). Copy such a folder, or any audio file, into the inbox
(default ~/Documents/meeting-inbox; MEETING_INBOX_DIR overrides), then run

    python inbox.py            import and transcribe what is waiting, then stop
    python inbox.py --watch    keep checking every 30 seconds
    python inbox.py --list     show what is waiting and change nothing

Each item becomes a meeting folder in the notes folder at once (the app lists it as Unfinished
while the transcript is written), the original moves to Imported/ inside the inbox, and the
engine writes the transcript. If that fails, the meeting stays Unfinished: open it in the app
and press Finish transcript. A folder still being recorded or copied is left alone.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

import portable

HERE = Path(__file__).resolve().parent
RATE = 16000
AUDIO = {".wav", ".m4a", ".mp3", ".flac", ".ogg", ".opus", ".aac", ".webm", ".mp4"}
SETTLE = 60  # seconds a file must be unchanged, so a half-copied one is not taken
DONE = "Imported"


def inbox_dir():
    return Path(os.environ.get("MEETING_INBOX_DIR") or Path.home() / "Documents" / "meeting-inbox")


def read_info(folder):
    try:
        info = json.loads((folder / "meeting.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return info if isinstance(info, dict) else None


def _settled(path, now):
    times = [path.stat().st_mtime]
    if path.is_dir():
        times += [p.stat().st_mtime for p in path.rglob("*")]
    return now - max(times) > SETTLE


def waiting(inbox, now=None):
    """Items ready to import: finished iPad folders, and audio files that have stopped changing."""
    now = time.time() if now is None else now
    found = []
    if not inbox.is_dir():
        return found
    for p in sorted(inbox.iterdir()):
        if p.name.startswith(".") or p.name == DONE:
            continue
        try:
            if p.is_dir():
                info = read_info(p)
                if info and info.get("finished") and (p / "audio.wav").exists() and _settled(p, now):
                    found.append(p)
            elif p.suffix.lower() in AUDIO and _settled(p, now):
                found.append(p)
        except OSError:
            continue
    return found


def slug(title):
    return re.sub(r"[^\w-]+", "-", title).strip("-")[:40]


def unique(path):
    if not path.exists():
        return path
    n = 2
    while path.with_name(f"{path.name}-{n}").exists():
        n += 1
    return path.with_name(f"{path.name}-{n}")


def stage(item, notes):
    """Make the meeting folder for an iPad recording. Returns (folder, title)."""
    import soundfile as sf

    info = read_info(item)
    started = datetime.fromisoformat(info["started"])
    if started.tzinfo is not None:  # the library compares against naive local times
        started = started.astimezone().replace(tzinfo=None)
    title = str(info.get("title") or "").strip()
    folder = unique(notes / (started.strftime("%Y-%m-%d_%H%M%S") + ("_" + slug(title) if slug(title) else "")))
    audio, rate = sf.read(item / "audio.wav", dtype="int16")
    if rate != RATE:
        raise ValueError(f"{item.name}: audio is {rate} Hz, expected {RATE}")
    if audio.ndim > 1:
        audio = audio[:, 0]
    if len(audio) < RATE:
        raise ValueError(f"{item.name}: less than a second of audio, nothing to transcribe")
    folder.mkdir(parents=True)
    partial = folder / ".audio.flac.partial"
    sf.write(partial, audio, RATE, subtype="PCM_16", format="FLAC")
    partial.replace(folder / "audio.flac")
    (folder / "meeting.json").write_text(json.dumps({
        "started": started.isoformat(), "source": info.get("device") or "iPad", "title": title,
    }), encoding="utf-8")
    return folder, title


def put_away(item, inbox):
    target = unique(inbox / DONE / item.name)
    target.parent.mkdir(exist_ok=True)
    shutil.move(str(item), str(target))
    return target


def engine(args, log):
    """Run engine.py like the app does, at low priority. Returns (exit code, the folder it reports)."""
    cmd = [sys.executable, str(HERE / "engine.py"), *args]
    extra = {}
    if os.name == "posix":
        extra["preexec_fn"] = lambda: os.nice(19)
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                            encoding="utf-8", errors="replace", **extra)
    done = None
    for line in proc.stdout:
        parts = line.rstrip("\n").split("\t")
        if parts[0] == "DONE" and len(parts) >= 2:
            done = Path(parts[1])
        elif parts[0] != "PROGRESS":
            log(line.rstrip())
    return proc.wait(), done


def keep_title(folder, title):
    """The engine names the meeting from the folder; put the exact title from the iPad back."""
    path = folder / "transcript.json"
    if not title or not path.exists():
        return
    data = json.loads(path.read_text(encoding="utf-8"))
    data["title"] = title
    tmp = path.with_suffix(".json.partial")
    tmp.write_text(json.dumps(data, indent=1), encoding="utf-8")
    tmp.replace(path)


def import_one(item, inbox, notes, log=print):
    if item.is_dir():
        folder, title = stage(item, notes)
        put_away(item, inbox)
        log(f"Imported {item.name} as {folder.name}; writing the transcript")
        rc, _ = engine([str(folder)], log)
        if rc == 0:
            keep_title(folder, title)
    else:
        moved = put_away(item, inbox)
        log(f"Importing {item.name}; writing the transcript")
        rc, done = engine(["--import", str(moved)], log)
        folder = done.parent if done else None
    log(f"{'Done' if rc == 0 else 'Transcript failed (press Finish transcript in the app)'}: {item.name}")
    return folder, rc


def run_once(inbox, notes, log=print, skipped=None):
    """Import everything waiting. skipped (a set) remembers refusals so --watch says each only once."""
    results = []
    skipped = set() if skipped is None else skipped
    for item in waiting(inbox):
        if item.name in skipped:
            continue
        try:
            results.append(import_one(item, inbox, notes, log))
        except (OSError, ValueError, KeyError) as exc:
            skipped.add(item.name)
            log(f"Skipped {item.name}: {exc}")
    return results


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--folder", type=Path, help="the inbox (default %(default)s)", default=inbox_dir())
    ap.add_argument("--watch", action="store_true", help="keep checking every 30 seconds")
    ap.add_argument("--list", action="store_true", help="show what is waiting and change nothing")
    args = ap.parse_args()
    inbox, notes = args.folder.expanduser(), portable.notes_dir()
    inbox.mkdir(parents=True, exist_ok=True)
    if args.list:
        for item in waiting(inbox):
            info = read_info(item) if item.is_dir() else None
            print(item.name, f"({info.get('title') or 'untitled'}, {info.get('seconds', 0):.0f} s)" if info else "")
        return 0
    lock = None
    try:
        import fcntl
        lock = open(inbox / ".inbox.lock", "w")
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except ImportError:
        pass
    except OSError:
        print("Another inbox.py is already importing from this inbox.")
        return 1
    skipped = set()
    while True:
        run_once(inbox, notes, skipped=skipped)
        if not args.watch:
            return 0
        time.sleep(30)


if __name__ == "__main__":
    sys.exit(main())
