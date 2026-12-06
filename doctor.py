"""Check that this computer can run Meeting Recorder, and say how to fix what is missing.

  python doctor.py            quick checks (a few seconds)
  python doctor.py --record   also records 2 seconds from the microphone
"""
import argparse
import importlib
import os
import platform
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import portable  # noqa: E402

problems = []


def line(ok, what, fix=""):
    print(f"  {'ok  ' if ok else 'FIX '} {what}")
    if not ok:
        problems.append(fix or what)
        if fix:
            print(f"        -> {fix}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--record", action="store_true")
    args = ap.parse_args()
    osname = "Windows" if portable.WINDOWS else "macOS" if portable.MAC else "Linux"
    print(f"Meeting Recorder check on {osname} ({platform.platform()}), Python {sys.version.split()[0]}")
    v = sys.version_info
    line(v >= (3, 12), f"Python {v.major}.{v.minor}", "install Python 3.12 or newer")
    pip = f"{Path(sys.executable).name} -m pip install -r requirements.txt"
    for mod, why in (("PySide6", "window"), ("soundcard", "recording"), ("sherpa_onnx", "speech engine"),
                     ("numpy", "audio"), ("scipy", "speakers"), ("soundfile", "FLAC files"), ("av", "phone recordings")):
        try:
            importlib.import_module(mod)
            line(True, f"{mod} ({why})")
        except Exception as exc:
            line(False, f"{mod} ({why}): {exc}", pip)
    try:
        from PySide6.QtMultimedia import QMediaPlayer  # noqa: F401
        line(True, "Qt audio playback")
    except Exception as exc:
        line(False, f"Qt audio playback: {exc}", "pip install --upgrade PySide6")
    if portable.LINUX and not os.environ.get("WAYLAND_DISPLAY"):
        import ctypes.util
        line(bool(ctypes.util.find_library("xcb-cursor")), "libxcb-cursor (Qt on X11)",
             "Ubuntu: sudo apt install libxcb-cursor0    Fedora: sudo dnf install xcb-util-cursor")

    models = portable.models_dir()
    try:
        import setup_models
        have = [setup_models.present(models, n, p) for n, _, p in setup_models.MODELS]
        line(all(have), f"speech models in {models} ({sum(have)}/{len(have)})", "python setup_models.py")
    except Exception as exc:
        line(False, f"speech models: {exc}", "python setup_models.py")

    notes = portable.notes_dir()
    try:
        notes.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=notes):
            pass
        line(True, f"meetings folder {notes}")
    except OSError as exc:
        line(False, f"meetings folder {notes}: {exc}", "check the folder's permissions or set MEETING_NOTES_DIR")
    try:
        import voices
        line(True, f"voice library {voices.library_dir()} ({len(voices.people())} people)")
    except Exception as exc:
        line(False, f"voice library: {exc}")

    try:
        import capture
        mics = capture.microphones()
        line(bool(mics), f"microphones: {len(mics)}" + (f", will use {dict(mics).get(capture.best_microphone())}"
                                                       if mics else ""),
             "allow microphone access (macOS: System Settings > Privacy > Microphone; Windows: Settings > "
             "Privacy > Microphone) and plug in or enable a mic")
        loop = capture._loopback() if mics else None
        print(f"  {'ok  ' if loop else 'note'} computer audio for online calls: "
              f"{'available' if loop else 'not available' + (' (install BlackHole on macOS)' if portable.MAC else '')}")
        if args.record and mics:
            folder = Path(tempfile.mkdtemp()) / "doctor"
            rec = capture.Recording(folder, mic_id=capture.best_microphone())
            time.sleep(2)
            rec.stop()
            heard = rec.samples > 16000 and not rec.failed
            line(heard, f"recorded {rec.samples / 16000:.1f} s from {rec.mic_name}, level {rec.level:.3f}",
                 "the microphone gave no audio: check privacy settings and the input device")
    except Exception as exc:
        line(False, f"sound system: {exc}",
             "Linux needs PulseAudio or PipeWire (pipewire-pulse); Fedora: sudo dnf install pulseaudio-libs")

    print()
    if problems:
        print(f"{len(problems)} thing(s) to fix, listed above.")
        return 1
    print("Everything needed is here. Start the app with the Meeting Recorder launcher.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
