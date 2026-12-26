#!/usr/bin/env python3
"""Keep people's recordings, voices and names out of this public repository.

    python3 tools/privacy_check.py            every tracked file (CI runs this)
    python3 tools/privacy_check.py --staged   what is about to be committed (the pre-commit hook)

Fails (exit 1) on:
  - recordings, transcripts, voice prints or names lists committed outside the test fixture folders
  - files over 5 MB
  - home-folder paths, e-mail addresses (other than example.com/org, localhost and GitHub's
    noreply), private network addresses, an Apple team ID, and anything that looks like a key
  - on your own computer only: the names in YOUR voice library and Names list (staff-names.json),
    plus any words in ~/.config/meeting-recorder/private-words.txt (one per line), except the
    copyright holders named in LICENSE. These lists
    never leave your computer; CI has none and skips this part.

Test data must be made up ("Jordan Lee", "Sam Park"). If a check is wrong about a line, add the
marker `privacy-ok` to that line, with a reason, and say why in the pull request.
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FIXTURES = ("flutter_app/test/fixtures/", "tests/fixtures/")
MEDIA = {".wav", ".flac", ".m4a", ".mp3", ".ogg", ".opus", ".aac", ".wma", ".webm", ".mp4", ".mkv", ".3gp",
         ".amr", ".npz", ".npy", ".onnx", ".raw", ".pcm"}
PRIVATE_FILES = {"transcript.json", "transcript.md", "meeting.json", "staff-names.json", "person.json",
                 "voiceprints.npz", "transcript-before-tidy.json", "transcript-before-combine.json",
                 "transcript-before-voice-check.json"}
MAX_BYTES = 5 * 1024 * 1024
ALLOWED_MAIL = re.compile(r"@(example\.(com|org|net)|localhost|users\.noreply\.github\.com|anthropic\.com)$", re.I)
PATTERNS = [
    ("home-folder path", re.compile(r"(/home/|/Users/|[A-Za-z]:\\\\?Users\\\\?)[A-Za-z0-9._-]+")),
    ("private network address", re.compile(
        r"\b(10\.\d{1,3}\.\d{1,3}\.\d{1,3}|172\.(1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3})\b")),
    ("Apple team ID", re.compile(r"DEVELOPMENT_TEAM\s*[=:]\s*(?!X{10})[A-Z0-9]{10}\b")),
    ("key or token", re.compile(r"(ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|sk-[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|"
                                r"-----BEGIN [A-Z ]*PRIVATE KEY-----|xox[abp]-[A-Za-z0-9-]{10,}|GOCSPX-[A-Za-z0-9_-]{10,})")),
]
MAIL = re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")
PLACEHOLDER_PATH = re.compile(r"/(home|Users)/(you|me|user|username|name|runner|<[^>]+>)\b")
SKIP_TEXT = ("LICENSE", "tools/privacy_check.py")


def git(*args):
    return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, check=True).stdout


def files(staged):
    out = git("diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z") if staged else git("ls-files", "-z")
    return [f for f in out.decode().split("\0") if f]


def content(path, staged):
    if staged:
        return git("show", f":{path}")
    p = ROOT / path
    return p.read_bytes() if p.is_file() else b""


def local_names():
    """Full names from this computer's voice library and Names list, and private-words.txt."""
    home = Path.home()
    words = set()
    libs = []
    env = os.environ.get("MEETING_VOICES")
    if env:
        libs.append(Path(env).expanduser())
    for settings in (home / ".config/meeting-recorder/settings.json",
                     home / "Library/Application Support/Meeting Recorder/settings.json",
                     Path(os.environ.get("APPDATA", home)) / "MeetingRecorder/settings.json"):
        try:
            chosen = json.loads(settings.read_text(encoding="utf-8")).get("voices_dir")
            if chosen:
                libs.append(Path(chosen).expanduser())
        except (OSError, ValueError, AttributeError):
            pass
    libs += [home / ".local/share/meeting-recorder/voices",
             home / "Library/Application Support/Meeting Recorder/voices",
             Path(os.environ.get("LOCALAPPDATA", home)) / "MeetingRecorder/voices"]
    for lib in libs:
        try:
            words.update(json.loads((lib / "staff-names.json").read_text(encoding="utf-8")).get("names", []))
        except (OSError, ValueError, AttributeError):
            pass
        if lib.is_dir():
            for person in lib.glob("*/person.json"):
                try:
                    words.add(json.loads(person.read_text(encoding="utf-8"))["name"])
                except (OSError, ValueError, KeyError, TypeError):
                    pass
    extra = home / ".config/meeting-recorder/private-words.txt"
    if extra.is_file():
        words.update(line.strip() for line in extra.read_text(encoding="utf-8").splitlines())
    # the copyright holders in LICENSE are public by definition (the maintainer is named as such)
    try:
        public = {m.strip().lower() for m in re.findall(r"Copyright \(c\) [\d, -]+(.+)", (ROOT / "LICENSE").read_text())}
    except OSError:
        public = set()
    # full names only (a lone first name like "Sam" is everywhere in made-up test data)
    return sorted({w.strip() for w in words if w and len(w.split()) >= 2 and w.strip().lower() not in public},
                  key=str.lower)


def main():
    staged = "--staged" in sys.argv
    names = [] if os.environ.get("CI") else local_names()
    name_re = re.compile(r"\b(" + "|".join(re.escape(n) for n in names) + r")\b", re.I) if names else None
    problems = []
    for path in files(staged):
        low = path.lower()
        in_fixtures = low.startswith(FIXTURES)
        if not in_fixtures and (Path(low).suffix in MEDIA or Path(low).name in PRIVATE_FILES):
            problems.append(f"{path}: recordings, transcripts, voice prints and names lists stay out of the repo")
            continue
        data = content(path, staged)
        if len(data) > MAX_BYTES:
            problems.append(f"{path}: {len(data) // 1024 // 1024} MB; keep big files out (models download at first run)")
        if path in SKIP_TEXT or b"\0" in data[:8000]:
            continue
        text = data.decode("utf-8", errors="replace")
        for n, line in enumerate(text.splitlines(), 1):
            if "privacy-ok" in line:
                continue
            for label, rx in PATTERNS:
                m = rx.search(line)
                if m and not (label == "home-folder path" and PLACEHOLDER_PATH.search(line)):
                    problems.append(f"{path}:{n}: {label}: {m.group(0)[:40]}")
            for m in MAIL.finditer(line):
                if not ALLOWED_MAIL.search(m.group(0)) and not re.search(r"@\d+x\.png", m.group(0)):
                    problems.append(f"{path}:{n}: e-mail address: {m.group(0)}")
            if name_re:
                for m in name_re.finditer(line):
                    problems.append(f"{path}:{n}: a name from your voice library or Names list: {m.group(0)}")
    if problems:
        print("Privacy check failed. This repository is public: people's names, recordings and addresses stay out.")
        print("Use made-up names in tests and examples. Details: CONTRIBUTING.md, 'Privacy'.\n")
        print("\n".join(problems))
        return 1
    where = "staged files" if staged else "tracked files"
    extra = f", {len(names)} local names" if names else (", no local name list (CI)" if os.environ.get("CI") else "")
    print(f"Privacy check passed ({where}{extra}).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
