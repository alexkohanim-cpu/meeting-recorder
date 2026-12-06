"""The few things that differ between Linux (Ubuntu, Fedora), Windows and macOS.

Folders (Linux keeps the places the app always used):

    what      Linux                              Windows                           macOS
    models    ~/.local/share/meeting-recorder    %LOCALAPPDATA%\\MeetingRecorder    ~/Library/Application Support/Meeting Recorder
    voices    (same folder)/voices               (same)\\voices                     (same)/voices
    settings  ~/.config/meeting-recorder         %APPDATA%\\MeetingRecorder         ~/Library/Application Support/Meeting Recorder
    cache     ~/.cache/meeting-recorder          %LOCALAPPDATA%\\MeetingRecorder\\cache  ~/Library/Caches/Meeting Recorder
    meetings  ~/Documents/meeting-notes on every system (MEETING_NOTES_DIR overrides)
"""
import contextlib
import os
import subprocess
import sys
import time
from pathlib import Path

WINDOWS = sys.platform == "win32"
MAC = sys.platform == "darwin"
LINUX = not WINDOWS and not MAC
NAME = "meeting-recorder"


def _home(*parts):
    return Path.home().joinpath(*parts)


def data_dir():
    """Speech models and the voice library."""
    if os.environ.get("MEETING_DATA"):
        return Path(os.environ["MEETING_DATA"])
    if WINDOWS:
        return Path(os.environ.get("LOCALAPPDATA") or _home("AppData", "Local")) / "MeetingRecorder"
    if MAC:
        return _home("Library", "Application Support", "Meeting Recorder")
    return Path(os.environ.get("XDG_DATA_HOME") or _home(".local", "share")) / NAME


def config_dir():
    """Window size, chosen microphone, where the voice library lives."""
    if WINDOWS:
        return Path(os.environ.get("APPDATA") or _home("AppData", "Roaming")) / "MeetingRecorder"
    if MAC:
        return data_dir()
    return Path(os.environ.get("XDG_CONFIG_HOME") or _home(".config")) / NAME


def cache_dir():
    if WINDOWS:
        return data_dir() / "cache"
    if MAC:
        return _home("Library", "Caches", "Meeting Recorder")
    return Path(os.environ.get("XDG_CACHE_HOME") or _home(".cache")) / NAME


def notes_dir():
    return Path(os.environ.get("MEETING_NOTES_DIR") or _home("Documents", "meeting-notes"))


def models_dir():
    return Path(os.environ.get("MEETING_MODELS") or data_dir() / "models")


@contextlib.contextmanager
def locked(path):
    """Hold an exclusive lock on a file; other processes asking for it wait their turn."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "a+b") as f:
        if WINDOWS:
            import msvcrt
            while True:
                try:
                    f.seek(0)
                    msvcrt.locking(f.fileno(), msvcrt.LK_LOCK, 1)  # retries for ~10 s, then raises
                    break
                except OSError:
                    time.sleep(0.5)
            try:
                yield
            finally:
                f.seek(0)
                msvcrt.locking(f.fileno(), msvcrt.LK_UNLCK, 1)
        else:
            import fcntl
            fcntl.flock(f, fcntl.LOCK_EX)
            try:
                yield
            finally:
                fcntl.flock(f, fcntl.LOCK_UN)


def quiet_process():
    """subprocess.Popen arguments for a helper that should not open a console window (Windows)."""
    return {"creationflags": subprocess.CREATE_NO_WINDOW} if WINDOWS else {}


def background_process():
    """As quiet_process(), and at a lower priority so the window stays smooth while it works."""
    if WINDOWS:
        return {"creationflags": subprocess.CREATE_NO_WINDOW | subprocess.BELOW_NORMAL_PRIORITY_CLASS}
    return {"preexec_fn": lambda: os.nice(10)}


def open_path(target):
    """Open a folder, file or web address with whatever the system uses for it."""
    target = str(target)
    if WINDOWS:
        os.startfile(target)  # noqa: S606 (opens with the registered application)
    elif MAC:
        subprocess.Popen(["open", target])
    else:
        subprocess.Popen(["xdg-open", target])


# Dates without zero padding: "%-d" works on Linux and macOS but not on Windows.
def day(d):
    return str(d.day)


def hour12(d):
    return f"{d.hour % 12 or 12}:{d.minute:02d} {'AM' if d.hour < 12 else 'PM'}"


def long_date(d):
    """Thursday, December 4, 2026"""
    return f"{d.strftime('%A, %B')} {d.day}, {d.year}"


def short_date(d, year=True):
    """Dec 4, 2026  /  Dec 4"""
    return f"{d.strftime('%b')} {d.day}, {d.year}" if year else f"{d.strftime('%b')} {d.day}"


WORKING = ".working"  # in a meeting folder while an engine writes its transcript


@contextlib.contextmanager
def working(folder, what="transcribing"):
    """Mark a meeting as being worked on, so the apps show it as busy and offer no second run."""
    import json
    import socket
    marker = Path(folder) / WORKING
    try:
        marker.write_text(json.dumps({"pid": os.getpid(), "host": socket.gethostname(), "what": what,
                                      "since": time.strftime("%Y-%m-%dT%H:%M:%S")}), encoding="utf-8")
    except OSError:
        pass
    try:
        yield
    finally:
        try:
            marker.unlink()
        except OSError:
            pass


def working_on(folder, max_age=6 * 3600):
    """What is being done to this meeting right now ("transcribing", "speakers"), or None.
    A marker from this computer counts while its process lives; one from another computer
    (a synced folder) for max_age seconds."""
    import json
    import socket
    marker = Path(folder) / WORKING
    try:
        data = json.loads(marker.read_text(encoding="utf-8"))
        age = time.time() - marker.stat().st_mtime
    except (OSError, ValueError):
        return None
    if data.get("host") == socket.gethostname():
        try:
            os.kill(int(data["pid"]), 0)
        except (OSError, ValueError, KeyError, TypeError):
            return None
        return data.get("what") or "transcribing"
    return (data.get("what") or "transcribing") if age < max_age else None

