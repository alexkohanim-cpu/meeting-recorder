"""Recording on Linux (PulseAudio or PipeWire), Windows (WASAPI) and macOS (Core Audio).

Audio goes to disk as it arrives (16 kHz mono 16-bit, mic.pcm and computer.pcm), so a crash never
loses the meeting; engine.py mixes the tracks when it writes the transcript.

Computer audio (for online calls) is recorded from the speakers' loopback on Linux and Windows.
macOS has no loopback: install BlackHole and pick it as the microphone, or the call's far side is
only heard through the laptop's speakers.
"""
import ctypes
import queue
import subprocess
import threading
import time

import numpy as np

import engine
import portable

RATE = engine.RATE
BLOCK = RATE // 5  # 0.2 s


def _soundcard():
    import soundcard  # imported late: on Linux it connects to the sound server when imported
    return soundcard


def microphones():
    """[(id, name)] of the microphones (no loopbacks)."""
    try:
        return [(str(m.id), m.name) for m in _soundcard().all_microphones()]
    except Exception:  # no sound server, no devices
        return []


def mic_kind(mid, name):
    """usb, bluetooth, builtin, jack or other: decides Auto's choice and how the list names it."""
    text = f"{mid} {name}".lower()
    if "usb" in text:
        return "usb"
    if any(k in text for k in ("bluez", "bluetooth", "airpods", "hands-free", "handsfree")):
        return "bluetooth"
    if any(k in text for k in ("digital microphone", "microphone array", "internal microphone",
                               "built-in microphone", "macbook")) or mid.endswith("_6__source"):
        return "builtin"
    if any(k in text for k in ("headphones stereo microphone", "headset microphone", "headphone mic",
                               "external microphone", "mic jack", "front mic", "rear mic")):
        return "jack"
    if any(k in text for k in SPEAKERPHONE_WORDS):
        return "usb"
    return "other"


# Room speakerphones and their wireless dongles: Windows names one "Microphone (Jabra Link 390)", with
# no "usb" in it, and Auto chose the laptop's own mic over it. (The Flutter app also asks the system
# how a device is connected, which the soundcard library here cannot.)
SPEAKERPHONE_WORDS = ("jabra", "speakerphone")


def mic_label(mid, name):
    """What the microphone list shows."""
    kind = mic_kind(mid, name)
    if kind == "builtin":
        return "Built-in mic (this computer)"
    if kind == "jack":
        return "Headset jack (silent unless one is plugged in)"
    if kind == "bluetooth":
        return f"{name} (Bluetooth headset)"
    if kind == "usb":
        return f"{name} (USB)"
    return name


def best_microphone(exclude=()):
    """What Auto records: a USB mic, else the built-in mic array, else another mic, else a Bluetooth
    headset, else the system default.

    A Bluetooth headset mostly hears whoever wears it, so it is not chosen for a room unless picked.
    Laptop defaults are often the empty headset jack, which records silence."""
    mics = [(mid, name) for mid, name in microphones() if mid not in exclude]
    for wanted in ("usb", "builtin", "other", "bluetooth"):
        for mid, name in mics:
            if mic_kind(mid, name) == wanted:
                return mid
    try:
        default = str(_soundcard().default_microphone().id)
        if default not in exclude:
            return default
    except Exception:
        pass
    return mics[0][0] if mics else None


def _mic(mic_id, strict=False):
    """The microphone with this id; when it is missing, Auto's choice (or an error when strict)."""
    sc = _soundcard()
    if mic_id:
        try:
            return sc.get_microphone(mic_id)
        except (IndexError, KeyError, ValueError, RuntimeError):
            if strict:
                raise
    best = best_microphone()
    if best:
        return sc.get_microphone(best)
    return sc.default_microphone()


# ---------------------------------------------------------------- Bluetooth headsets (Linux)
# Bluetooth headphones play music in A2DP, which has no microphone. Their mic exists only in the
# headset (HFP) profile, which also turns playback into phone quality. So the list offers each
# connected headset as "use its mic", switches the profile just for a test or a recording, and
# switches it back afterwards. Windows and macOS switch profiles by themselves.

HEADSET_PROFILES = ("headset-head-unit-msbc", "headset-head-unit", "headset-head-unit-cvsd",
                    "headset_head_unit", "handsfree_head_unit")


def _pactl_cards():
    if not portable.LINUX:
        return []
    try:
        out = subprocess.run(["pactl", "-f", "json", "list", "cards"], capture_output=True, text=True,
                             timeout=5).stdout
        import json
        return json.loads(out or "[]")
    except Exception:
        return []


def bluetooth_headsets():
    """[(card, name)] of connected Bluetooth headsets whose mic is off (they are in a music profile)."""
    out = []
    for card in _pactl_cards():
        if not card.get("name", "").startswith("bluez_card."):
            continue
        profiles = card.get("profiles") or {}
        if card.get("active_profile") in HEADSET_PROFILES:
            continue  # its mic is already on and listed among the microphones
        if any(p in profiles and profiles[p].get("available", "yes") != "no" for p in HEADSET_PROFILES):
            name = (card.get("properties") or {}).get("device.description") or card["name"]
            out.append((card["name"], name))
    return out


def card_profile(card):
    for c in _pactl_cards():
        if c.get("name") == card:
            return c.get("active_profile")
    return None


def set_card_profile(card, profile):
    try:
        subprocess.run(["pactl", "set-card-profile", card, profile], capture_output=True, timeout=5)
    except Exception:
        pass


def headset_mic_on(card, wait=6.0):
    """Switch a Bluetooth headset to its headset profile. Returns (mic id, profile to restore).
    Raises RuntimeError when its mic does not appear."""
    before = card_profile(card)
    profiles = next((c.get("profiles") or {} for c in _pactl_cards() if c.get("name") == card), {})
    target = next((p for p in HEADSET_PROFILES if p in profiles), None)
    if target is None:
        raise RuntimeError("this headset has no microphone profile")
    set_card_profile(card, target)
    address = card.split(".", 1)[1]
    deadline = time.monotonic() + wait
    while time.monotonic() < deadline:
        for mid, _name in microphones():
            if mid.startswith("bluez_input.") and address in mid:
                return mid, before
        time.sleep(0.25)
    if before:
        set_card_profile(card, before)
    raise RuntimeError("the headset's microphone did not turn on")


class MicTest:
    """Record a few seconds from one microphone, to show its level and play it back."""

    def __init__(self, mic_id, seconds=5.0):
        self.seconds = seconds
        self.level = 0.0
        self.audio = None
        self.error = None
        self.done = False
        self.stopping = False
        self.mic_name = ""
        self.thread = threading.Thread(target=self._run, args=(mic_id,), daemon=True)
        self.thread.start()

    def _run(self, mic_id):
        if portable.WINDOWS:
            ctypes.windll.ole32.CoInitializeEx(None, 0)
        chunks = []
        try:
            device = _mic(mic_id, strict=True)
            self.mic_name = device.name
            with device.recorder(samplerate=RATE, channels=1, blocksize=BLOCK // 4) as rec:
                need = int(self.seconds * RATE)
                got = 0
                while got < need and not self.stopping:
                    x = rec.record(numframes=BLOCK // 4)
                    x = np.nan_to_num((x[:, 0] if x.ndim == 2 else x).astype(np.float32))
                    chunks.append(x)
                    got += len(x)
                    self.level = float(np.sqrt(np.mean(x ** 2))) if len(x) else 0.0
            self.audio = np.concatenate(chunks) if chunks else np.zeros(0, np.float32)
        except Exception as exc:
            self.error = str(exc) or exc.__class__.__name__
        self.done = True

    def stop(self):
        self.stopping = True


def judge_level(audio):
    """(ok, sentence) about a short test recording of someone talking.

    Calibrated on this laptop's own meetings: talk measures 0.07-0.19 RMS in 0.2 s blocks."""
    if audio is None or len(audio) < RATE // 2:
        return False, "Too short to judge. Test again and talk for the whole few seconds."
    n = len(audio) // BLOCK
    blocks = audio[: n * BLOCK].reshape(n, BLOCK) if n else audio[None, :]
    loud = float(np.percentile(np.sqrt((blocks ** 2).mean(1)), 90))
    clipped = float((np.abs(audio) > 0.99).mean())
    if loud < 0.004:
        return False, "Nothing heard: this microphone records silence. Pick another one."
    if clipped > 0.002:
        return False, ("Too loud: the sound is distorting. Move the microphone further away or lower its "
                       "input volume in the sound settings.")
    if loud < 0.02:
        return False, ("Very quiet. Fine for whoever sits closest, but others may be lost: put the microphone "
                       "in the middle of the table, or pick another one.")
    return True, "Good level."


def _source_exists(mic_id):
    """Is this microphone still connected? Only Linux needs the check (see _run_mic); Windows reports
    a vanished device as an error. When the sound server cannot be asked, assume it is there."""
    if not portable.LINUX or not mic_id:
        return True
    try:
        out = subprocess.run(["pactl", "list", "short", "sources"], capture_output=True, text=True, timeout=2)
    except Exception:
        return True
    if out.returncode != 0:
        return True
    return any(line.split("\t")[1:2] == [mic_id] for line in out.stdout.splitlines())


def _loopback():
    """The speakers' own sound, or None where the system cannot record it (macOS)."""
    sc = _soundcard()
    try:
        return sc.get_microphone(str(sc.default_speaker().id), include_loopback=True)
    except (IndexError, KeyError, ValueError):
        try:
            return sc.get_microphone(str(sc.default_speaker().name), include_loopback=True)
        except (IndexError, KeyError, ValueError):
            return None


class KeepAwake:
    """Stop the computer sleeping while a meeting is recorded."""

    def __init__(self):
        self.proc = None
        try:
            if portable.WINDOWS:
                # ES_CONTINUOUS | ES_SYSTEM_REQUIRED: holds until reset from the same thread
                ctypes.windll.kernel32.SetThreadExecutionState(0x80000000 | 0x00000001)
            elif portable.MAC:
                import os
                self.proc = subprocess.Popen(["caffeinate", "-i", "-w", str(os.getpid())])
            else:
                import shutil
                if shutil.which("systemd-inhibit"):
                    self.proc = subprocess.Popen(
                        ["systemd-inhibit", "--what=sleep:idle", "--who=Meeting Recorder",
                         "--why=Recording a meeting", "sleep", "infinity"])
        except Exception:
            self.proc = None  # recording matters more than staying awake

    def release(self):
        try:
            if portable.WINDOWS:
                ctypes.windll.kernel32.SetThreadExecutionState(0x80000000)
            elif self.proc:
                self.proc.terminate()
        except Exception:
            pass


class Recording:
    """One meeting being recorded. Call stop() to finish; the folder then holds the raw tracks."""

    def __init__(self, folder, computer_audio=False, mic_id=None):
        self.folder = folder
        self.folder.mkdir(parents=True)
        self.paused = False
        self.level = 0.0
        self.samples = 0
        self.last_sound = time.monotonic()
        self.failed = False
        self.stopping = False
        self.note = ""  # something the window should tell the person (e.g. no computer audio on macOS)
        self.live = queue.Queue()
        self.threads = []
        self.mic_lost = False  # no microphone at the moment: the mic track is being filled with silence
        self.news = []  # [(monotonic time, text)]: things the window should announce (mic switched or lost)
        self._switch_to = None
        mic = _mic(mic_id)  # fails here, before anything starts, when there is no microphone at all
        self.mic_name, self.mic_id = mic.name, str(mic.id)
        tracks = [("mic.pcm", mic, True)]
        if computer_audio:
            loop = _loopback()
            if loop is None:
                self.note = ("This computer cannot record its own sound, so only the microphone is recorded. "
                             "On a Mac, install BlackHole to record calls.")
            else:
                tracks.append(("computer.pcm", loop, False))
        for name, device, is_mic in tracks:
            target = self._run_mic if is_mic else self._run
            t = threading.Thread(target=target, args=(device, self.folder / name), daemon=True)
            t.start()
            self.threads.append(t)
        self.awake = KeepAwake()

    def switch_mic(self, mic_id):
        """Carry on recording from another microphone (None = Auto's choice)."""
        self._switch_to = mic_id or best_microphone() or ""

    def _tell(self, text):
        self.news.append((time.monotonic(), text))

    def _run(self, device, path):
        if portable.WINDOWS:  # Core Audio needs COM on every thread that uses it
            ctypes.windll.ole32.CoInitializeEx(None, 0)
        try:
            with open(path, "wb") as f, device.recorder(samplerate=RATE, channels=1, blocksize=BLOCK) as rec:
                while not self.stopping:
                    x = rec.record(numframes=BLOCK)
                    x = x[:, 0] if x.ndim == 2 else x
                    x = np.nan_to_num(x.astype(np.float32))
                    if self.paused:
                        continue
                    f.write((np.clip(x, -1, 1) * 32767).astype("<i2").tobytes())
                    f.flush()
        except Exception:
            if not self.stopping:
                self.failed = True
        if not self.stopping:
            self.failed = True

    def _silence(self, f, seconds):
        """Keep the mic track as long as the meeting while no microphone is recording, so it stays
        in step with the computer-audio track and with the clock."""
        n = int(seconds * RATE)
        if n > 0 and not self.paused:
            f.write(np.zeros(n, "<i2").tobytes())
            f.flush()
            self.samples += n

    def _run_mic(self, device, path):
        """The microphone track. Switches microphone when asked, and when one disappears mid-meeting
        (unplugged, Bluetooth out of range) carries on with the next best one."""
        if portable.WINDOWS:
            ctypes.windll.ole32.CoInitializeEx(None, 0)
        gap_since = None  # when the last microphone stopped delivering sound
        lost = set()
        with open(path, "wb") as f:
            while not self.stopping:
                if device is None:
                    want = self._switch_to
                    self._switch_to = None
                    try:
                        device = _mic(want, strict=True) if want else None
                    except Exception:
                        device = None
                    if device is None:
                        mid = best_microphone(exclude=lost) or best_microphone()
                        try:
                            device = _mic(mid, strict=True) if mid else None
                        except Exception:
                            device = None
                    if device is None:
                        if not self.mic_lost:
                            self.mic_lost = True
                            self._tell(f"{mic_label(self.mic_id, self.mic_name)} stopped and no other microphone "
                                       "was found. Plug one in: the recording carries on as soon as there is one.")
                        time.sleep(1.0)
                        now = time.monotonic()
                        self._silence(f, now - (gap_since or now))  # the timer keeps going meanwhile
                        gap_since = now
                        lost.clear()  # the same mic may come back (Bluetooth back in range)
                        continue
                mid = str(device.id)  # the id is kept by the device object; its name asks the server
                try:
                    name = device.name
                except Exception:
                    name = mid
                try:
                    with device.recorder(samplerate=RATE, channels=1, blocksize=BLOCK) as rec:
                        if gap_since is not None:
                            self._silence(f, time.monotonic() - gap_since)
                            gap_since = None
                        changed = mid != self.mic_id or self.mic_lost
                        self.mic_name, self.mic_id, self.mic_lost = name, mid, False
                        if changed:
                            self._tell(f"Now recording from {mic_label(self.mic_id, self.mic_name)}.")
                        lost.discard(self.mic_id)
                        blocks = 0
                        while not self.stopping and self._switch_to is None:
                            blocks += 1
                            if blocks % 5 == 0 and not _source_exists(self.mic_id):
                                # PipeWire moves a stream whose mic vanished onto the default input
                                # (often the empty headset jack) instead of reporting an error.
                                raise RuntimeError("microphone disappeared")
                            x = rec.record(numframes=BLOCK)
                            x = np.nan_to_num((x[:, 0] if x.ndim == 2 else x).astype(np.float32))
                            if self.paused:
                                continue
                            f.write((np.clip(x, -1, 1) * 32767).astype("<i2").tobytes())
                            f.flush()
                            self.samples += len(x)
                            self.level = float(np.sqrt(np.mean(x ** 2))) if len(x) else 0.0
                            if self.level > 0.002:
                                self.last_sound = time.monotonic()
                            self.live.put(x)
                    gap_since = time.monotonic()  # asked to switch
                except Exception:
                    if self.stopping:
                        break
                    gap_since = gap_since or time.monotonic()
                    lost.add(mid)
                    self._tell(f"{mic_label(mid, name)} stopped working. Switching microphone…")
                device = None
                self.level = 0.0

    def stop(self):
        self.stopping = True
        for t in self.threads:
            t.join(timeout=5)
        self.awake.release()
        self.live.put(None)


def _live_names():
    """(LiveNames, voice-print extractor), or (None, None) when the library is empty or unusable."""
    try:
        import sherpa_onnx
        import voices
        names = voices.LiveNames()
        if not names or not engine.VOICE_MODEL.exists():
            return None, None
        ex = sherpa_onnx.SpeakerEmbeddingExtractor(
            sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=str(engine.VOICE_MODEL), num_threads=2))
        return names, ex
    except Exception:
        return None, None


def _who(names, ex, speech):
    try:
        stream = ex.create_stream()
        stream.accept_waveform(RATE, engine.normalize(speech)[:RATE * 19])
        stream.input_finished()
        return names.name(np.array(ex.compute(stream)), len(speech) / RATE)
    except Exception:
        return None  # a name is a bonus; never stop the preview for it


def preview(rec, show):
    """Rough running text while recording, one line each time someone pauses, with the speaker's
    name when the voice library clearly knows the voice. show(text, name or None) is called from
    this thread; the window must hand it over to its own thread."""
    try:
        detector, asr = engine.vad(), engine.recognizer(threads=2)
        names, ex = _live_names()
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
                    show(text, _who(names, ex, speech) if names else None)
    except Exception as exc:  # the preview must never take the recording down
        show(f"[live preview stopped: {exc}. Recording continues.]", None)
