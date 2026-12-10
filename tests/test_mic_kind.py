"""Which microphone Auto picks (capture.mic_kind). flutter_app/test/mics_test.dart checks the same
names, plus the system's connection type that only the Flutter app has."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import capture  # noqa: E402

CASES = [
    # (id, name, kind) as PulseAudio/PipeWire (Linux) and Windows name them
    ("alsa_input.usb-_Jabra_Link_390_0000-00.mono-fallback", "Jabra Link 390 Mono", "usb"),
    ("{0.0.1.00000000}.{guid-1}", "Microphone (Jabra Link 390)", "usb"),
    ("{0.0.1.00000000}.{guid-2}", "Echo Cancelling Speakerphone (Jabra Speak2 75)", "usb"),
    ("{0.0.1.00000000}.{guid-3}", "Microphone Array (Realtek(R) Audio)", "builtin"),
    ("{0.0.1.00000000}.{guid-4}", "Headset Microphone (Realtek(R) Audio)", "jack"),
    ("bluez_input.00_11_22_33_44_55.0", "Jabra Speak2 75", "bluetooth"),
    ("{0.0.1.00000000}.{guid-5}", "Microphone (Some Webcam)", "other"),
]


def test_mic_kind():
    for mid, name, kind in CASES:
        assert capture.mic_kind(mid, name) == kind, (name, capture.mic_kind(mid, name))


def test_auto_prefers_speakerphone_over_laptop_mic(monkeypatch):
    mics = [("{0.0.1.00000000}.{guid-3}", "Microphone Array (Realtek(R) Audio)"),
            ("{0.0.1.00000000}.{guid-1}", "Microphone (Jabra Link 390)")]
    monkeypatch.setattr(capture, "microphones", lambda: mics)
    assert capture.best_microphone() == "{0.0.1.00000000}.{guid-1}"
