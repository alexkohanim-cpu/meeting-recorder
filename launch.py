"""Start Meeting Recorder on Linux, Windows or macOS (what the launchers and shortcuts run).

On a Linux X11 desktop Qt needs libxcb-cursor; until it is installed the older GTK window opens
instead, so the launcher keeps working (`python doctor.py` says what to install).
"""
import os
import runpy
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))


def qt_can_open_a_window():
    if not sys.platform.startswith("linux") or os.environ.get("WAYLAND_DISPLAY") or os.environ.get("QT_QPA_PLATFORM"):
        return True
    import ctypes.util
    return bool(ctypes.util.find_library("xcb-cursor"))


if __name__ == "__main__":
    os.chdir(HERE)
    if not qt_can_open_a_window() and (HERE / "app_gtk.py").exists():
        sys.argv[0] = str(HERE / "app_gtk.py")
        runpy.run_path(str(HERE / "app_gtk.py"), run_name="__main__")
    else:
        sys.argv[0] = str(HERE / "app.py")
        runpy.run_path(str(HERE / "app.py"), run_name="__main__")
