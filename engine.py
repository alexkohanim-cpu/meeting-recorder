"""Offline speech engine: Parakeet for words, TitaNet voice prints (speakers.py) for speakers.

Usage: python engine.py <meeting-folder> [--speakers N]
       python engine.py --import <audio-file> [--speakers N]
       python engine.py --improve <meeting-folder>   (slower, more accurate words)
       python engine.py --respeak <meeting-folder> [--speakers N]   (speakers only, quick)
       python engine.py --learn <meeting-folder>   (teach the voice library this meeting's names)
"""
import argparse
import json
import os
import re
import shutil
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path

import numpy as np
import sherpa_onnx
import soundfile as sf

import portable
import combine as twomic
import intros
import speakers
import tidy
import voices as voicelib

RATE = 16000
MODELS = portable.models_dir()
NOTES = portable.notes_dir()
ASR_MODELS = {"parakeet-tdt-0.6b-v2": "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8",
              "parakeet-unified-en-0.6b": "sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming"}
ASR_NAME = os.environ.get("MEETING_ASR") or "parakeet-unified-en-0.6b"  # roll back: parakeet-tdt-0.6b-v2
ASR = MODELS / ASR_MODELS[ASR_NAME]
# the newer model sometimes skips a whole phrase; this one reads the recording again to fill those holes
FILL_NAME = "parakeet-tdt-0.6b-v2"
FILL = ASR_NAME != FILL_NAME and os.environ.get("MEETING_FILL", "1") != "0"
IMPROVE_MODEL = "large-v3-turbo"
VOICE_MODEL = MODELS / "nemo_en_titanet_large.onnx"


def recognizer(threads=6, model=None):
    folder = MODELS / ASR_MODELS[model] if model else ASR
    return sherpa_onnx.OfflineRecognizer.from_transducer(
        encoder=str(folder / "encoder.int8.onnx"),
        decoder=str(folder / "decoder.int8.onnx"),
        joiner=str(folder / "joiner.int8.onnx"),
        tokens=str(folder / "tokens.txt"),
        num_threads=threads,
        model_type="nemo_transducer",
    )


def vad():
    cfg = sherpa_onnx.VadModelConfig()
    cfg.silero_vad.model = str(MODELS / "silero_vad.onnx")
    cfg.silero_vad.min_silence_duration = 0.5
    cfg.silero_vad.max_speech_duration = 15
    cfg.sample_rate = RATE
    return sherpa_onnx.VoiceActivityDetector(cfg, buffer_size_in_seconds=60)


def normalize(x):
    """Lift quiet, far-from-the-laptop speech without amplifying pure silence.

    Spelled out exactly (peak from the whole-number 16-bit samples, gain applied in double
    precision) so the Flutter app's Dart and the iPad's Swift give the model the very same input.
    """
    if not len(x):
        return x
    q = np.abs(np.rint(np.asarray(x, dtype=np.float32) * 32768).astype(np.int32))
    pos = 0.999 * (len(q) - 1)  # the 99.9th percentile, interpolated as numpy.percentile does
    lo = int(pos)
    hi = min(lo + 1, len(q) - 1)
    part = np.partition(q, sorted({lo, hi}))
    peak = (float(part[lo]) + (float(part[hi]) - float(part[lo])) * (pos - lo)) / 32768
    if peak < 0.003:
        return x
    gain = min(0.7 / peak, 20.0)
    return np.clip(np.asarray(x, dtype=np.float64) * gain, -1.0, 1.0).astype(np.float32)


def decode(rec, x):
    stream = rec.create_stream()
    stream.accept_waveform(RATE, normalize(x))
    rec.decode_stream(stream)
    return stream.result


def chunks(audio, low=18.0, high=28.0):
    """Cut the whole recording at the quietest point between low and high seconds.

    Nothing is dropped, so quiet speech a voice detector would skip still gets read.
    """
    start, frame = 0, RATE // 5
    while start < len(audio):
        if len(audio) - start <= high * RATE:
            yield start, audio[start:]
            return
        a, b = start + int(low * RATE), start + int(high * RATE)
        n = (b - a) // frame
        # Whole-number energy of the 16-bit samples: every implementation (this one, the iPad's
        # Swift, the Flutter app's Dart) picks exactly the same cut, so their words can be compared.
        q = np.rint(audio[a:a + n * frame] * 32768).astype(np.int64)
        energy = (q * q).reshape(n, frame).sum(axis=1)
        cut = a + int(energy.argmin()) * frame + frame // 2
        yield start, audio[start:cut]
        start = cut


def words_of(result, offset, scored=False):
    """Words from tokens ("▁" starts a word). scored: each word also gets "lp", the mean
    log-probability of its tokens (how sure the model is), which combine uses to choose words."""
    words, lps = [], []
    probs = list(result.ys_log_probs) if scored else []
    for k, (token, t) in enumerate(zip(result.tokens, result.timestamps)):
        token = token.replace("▁", " ")
        if token.startswith(" ") or not words:
            words.append({"t": offset + t, "end": offset + t + 0.08, "w": token.strip()})
            lps.append([])
        else:
            words[-1]["w"] += token
            words[-1]["end"] = offset + t + 0.08
        if scored:
            lps[-1].append(float(probs[k]) if k < len(probs) else 0.0)
    if scored:
        for w, p in zip(words, lps):
            w["lp"] = twomic._mean(p)
    return [w for w in words if w["w"]]


def tell_apart(folder, audio, words, people, progress, typed=None):
    """Set each word's speaker (people=0 lets the voices decide how many there are), keep the voice
    prints, and recognise voices from the library. Returns segments and {speaker: (name, score)}."""
    segments, prints, spans = speakers.assign_with_prints(normalize(audio), words, VOICE_MODEL, people, progress)
    if not words:
        return segments, {}
    if tidy_words(words):
        segments = speakers.segments_of(words)
    voicelib.save_prints(folder, prints, spans)
    prints, spans = voicelib.load_prints(folder)  # recognise from the prints as saved, as suggest and learn do
    found = voicelib.voices_in(words, prints, spans)
    # Joining two voices that both resemble one known person was tried and joined different
    # people more often than the same one (AMI + ICSI test), so a split stays for you to name twice.
    typed = typed or {}
    unnamed = {s: v for s, v in found.items() if str(s) not in typed}
    return segments, voicelib.recognize(unnamed, skip_names=typed.values())


def apply_intros(data, prints, spans):
    """Suggest names for unnamed speakers who introduced themselves ("I'm Sam, ..."; see intros.py).
    Sets data["introduced"] = {speaker: {"quote", "t"}} for those suggestions. Returns the names."""
    words = data.get("words") or []
    names = data.setdefault("names", {})
    guessed = data.setdefault("guessed", {})
    found = voicelib.voices_in(words, prints, spans) if words else {}
    taken = {n.strip().lower() for n in names.values()}
    introduced = {}
    for spk, (name, score, quote, t) in intros.suggest(words, prints, spans, found, {int(k) for k in names},
                                                        voicelib.people().values(), voicelib.staff_names()).items():
        if name.strip().lower() in taken:
            continue  # someone else in this meeting already has that name
        names[str(spk)], guessed[str(spk)] = name, score
        introduced[str(spk)] = {"quote": quote, "t": t}
        taken.add(name.strip().lower())
    data["introduced"] = introduced
    return [v for v in (names[s] for s in introduced)]


def introduce(folder):
    """apply_intros() on a saved meeting, writing it back only when something changed."""
    loaded = voicelib.load_prints(folder)
    if loaded is None:
        return []
    path = folder / "transcript.json"
    data = json.loads(path.read_text(encoding="utf-8"))
    before = (dict(data.get("names", {})), data.get("introduced"))
    added = apply_intros(data, *loaded)
    if (data.get("names"), data.get("introduced")) != before:
        tmp = folder / "transcript.json.partial"
        tmp.write_text(json.dumps(data, indent=1), encoding="utf-8")
        tmp.replace(path)
        render(folder)
    return added


def with_guesses(names, guesses):
    """Typed names win; the library fills in the rest. Returns names and the guessed scores."""
    names = dict(names)
    guessed = {}
    for s, (name, score) in guesses.items():
        if str(s) not in names:
            names[str(s)] = name
            guessed[str(s)] = score
    return names, guessed


def label(words, segments):
    """Give each word the speaker whose segment overlaps it, else the nearest one."""
    if not segments:
        for w in words:
            w["spk"] = 0
        return
    starts = np.array([s[0] for s in segments])
    ends = np.array([s[1] for s in segments])
    for w in words:
        overlap = np.minimum(ends, w["end"]) - np.maximum(starts, w["t"])
        w["spk"] = segments[int(overlap.argmax())][2]


def turns(words):
    out = []
    for w in words:
        last = out[-1] if out else None
        long_pause = last and w["t"] - last["end"] > 20
        too_long = last and w["t"] - last["start"] > 90 and last["text"].endswith((".", "?", "!"))
        if not last or last["spk"] != w["spk"] or long_pause or too_long:
            out.append({"start": w["t"], "end": w["end"], "spk": w["spk"], "text": w["w"]})
        else:
            last["text"] += " " + w["w"]
            last["end"] = w["end"]
    return out


def turn_words(words):
    """[(first, last)] word indexes of each turn, in the same order as turns(words)."""
    out, n = [], 0
    for t in turns(words):
        count = len(t["text"].split(" "))
        out.append((n, n + count - 1))
        n += count
    return out


def tidy_words(words):
    """Give one- and two-word scraps back to the person talking on both sides (see tidy.py).
    Returns how many scraps moved."""
    moves = tidy.tidy_moves(words, turns(words), turn_words(words))
    for first, last, spk in moves:
        for w in words[first:last + 1]:
            w["spk"] = spk
    return len(moves)


def tidy_meeting(folder):
    """Tidy short bits in a meeting written before this was automatic. Keeps the previous transcript
    as transcript-before-tidy.json (once), so it can be undone. Returns how many scraps moved."""
    with portable.locked(folder / ".learn.lock"):
        path = folder / "transcript.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        words = data.get("words") or []
        if not words or data.get("tidied") is not None:
            return 0
        backup = folder / "transcript-before-tidy.json"
        if not backup.exists():
            shutil.copy2(path, backup)
        moved = tidy_words(words)
        left = {w["spk"] for w in words}
        for table in (data.setdefault("names", {}), data.setdefault("guessed", {})):
            for s in [s for s in table if int(s) not in left]:
                del table[s]  # a speaker made only of scraps is gone
        data.update({"turns": turns(words), "segments": speakers.segments_of(words), "tidied": moved})
        tmp = folder / "transcript.json.partial"
        tmp.write_text(json.dumps(data, indent=1), encoding="utf-8")
        tmp.replace(path)
        render(folder)
    print(f"TIDIED\t{folder.name}\t{moved}", flush=True)
    return moved


def reassign(data, first, last, spk=None, name=None):
    """Give words first..last (inclusive) to speaker spk, or to the person called name (an existing
    speaker of that name in this meeting, else a new speaker). Returns the speaker used."""
    words = data["words"]
    names = data.setdefault("names", {})
    guessed = data.setdefault("guessed", {})
    if name:
        same = [s for s, n in names.items() if n.strip().lower() == name.strip().lower()]
        if same:
            spk = int(same[0])
        else:
            spk = max(w["spk"] for w in words) + 1
            names[str(spk)] = name.strip()
    for w in words[first:last + 1]:
        w["spk"] = spk
    left = {w["spk"] for w in words}
    for table in (names, guessed, data.setdefault("introduced", {})):
        for s in [s for s in table if int(s) not in left]:
            del table[s]  # a speaker with no words left is gone
    data["turns"] = turns(words)
    data["segments"] = speakers.segments_of(words)
    data["edited"] = True  # Redo speakers would replace these fixes
    return spk


def clock(t):
    h, rest = divmod(int(t), 3600)
    m, s = divmod(rest, 60)
    return f"{h}:{m:02d}:{s:02d}" if h else f"{m}:{s:02d}"


def render(folder):
    """Write transcript.md from transcript.json, applying any speaker names."""
    data = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    names = data.get("names", {})
    order = []
    for t in data["turns"]:
        if t["spk"] not in order:
            order.append(t["spk"])
    who = {s: names.get(str(s)) or f"Speaker {i + 1}" for i, s in enumerate(order)}
    lines = [f"# {data.get('title') or 'Meeting ' + folder.name}", "", f"Length {clock(data['seconds'])}, {len(order)} speaker(s).", ""]
    for t, how in zip(data["turns"], tidy.layout(data["turns"])):
        if how == "aside":
            lines[-2] += f" [{who[t['spk']]}: {t['text']}]"
        elif how == "continue":
            lines[-2] += " " + t["text"]
        else:
            lines += [f"**{who[t['spk']]}** ({clock(t['start'])})", t["text"], ""]
    if not data["turns"]:
        lines.append("No speech was recognised. Play the audio file to check the microphone.")
    out = folder / "transcript.md"
    out.write_text("\n".join(lines), encoding="utf-8")
    return out


def load(folder):
    """Return mono 16 kHz audio, assembling it from raw recording tracks if needed."""
    flac = folder / "audio.flac"
    wav = folder / "audio.wav"
    if not flac.exists() and wav.exists():  # recorded by the Flutter or iPad app; kept as it is
        audio, rate = sf.read(wav, dtype="float32")
        assert rate == RATE
        return audio[:, 0] if audio.ndim > 1 else audio
    if not flac.exists():
        tracks = [
            np.fromfile(p, dtype=np.int16).astype(np.float32) / 32768
            for p in (folder / "mic.pcm", folder / "computer.pcm")
            if p.exists()
        ]
        if not tracks:
            raise SystemExit(f"No audio found in {folder}")
        mix = np.zeros(max(map(len, tracks)), dtype=np.float32)
        for t in tracks:
            mix[: len(t)] += t
        tmp = folder / "audio.partial.flac"
        sf.write(tmp, np.clip(mix, -1, 1), RATE, subtype="PCM_16")
        tmp.replace(flac)
        for p in folder.glob("*.pcm"):
            p.unlink()
    audio, rate = sf.read(flac, dtype="float32")
    assert rate == RATE
    return audio


def meeting_time(path):
    """When the meeting happened: a date like "Oct 19 at 09-32" in the file name, else the file's time."""
    saved = datetime.fromtimestamp(path.stat().st_mtime)
    found = re.search(r"\b([A-Z][a-z]{2}) (\d{1,2}) at (\d{1,2})[-:.](\d{2})\b", path.stem)
    if found:
        month, day, hour, minute = found.groups()
        for year in (saved.year, saved.year - 1):
            try:
                named = datetime.strptime(f"{year} {month} {day} {hour} {minute}", "%Y %b %d %H %M")
            except ValueError:
                continue
            if named <= saved + timedelta(days=2):  # the file cannot be older than its meeting
                return named
    return saved


def decode_audio(path):
    """Any audio or video file as 16 kHz mono float32 (PyAV; the same decoding faster-whisper uses)."""
    import av

    chunks = []
    with av.open(str(path)) as box:
        stream = next(s for s in box.streams if s.type == "audio")
        resample = av.AudioResampler(format="s16", layout="mono", rate=RATE)
        for frame in box.decode(stream):
            for out in resample.resample(frame):
                chunks.append(out.to_ndarray().reshape(-1))
        for out in resample.resample(None):
            chunks.append(out.to_ndarray().reshape(-1))
    return np.concatenate(chunks).astype(np.float32) / 32768 if chunks else np.zeros(0, np.float32)


def audio_in(path, work):
    """The recording itself: a phone recorder's .zip download holds it next to its own transcript."""
    if path.suffix.lower() != ".zip":
        return path
    import zipfile
    with zipfile.ZipFile(path) as z:
        names = [n for n in z.namelist()
                 if Path(n).suffix.lower() in (".m4a", ".mp3", ".wav", ".flac", ".ogg", ".opus", ".aac", ".webm", ".mp4")]
        if not names:
            raise SystemExit(f"{path.name} holds no recording.")
        biggest = max(names, key=lambda n: z.getinfo(n).file_size)
        target = work / ("second-source" + Path(biggest).suffix.lower())
        with z.open(biggest) as src, open(target, "wb") as dst:
            shutil.copyfileobj(src, dst)
    return target


def import_file(path):
    audio = decode_audio(path)
    folder = NOTES / (time.strftime("%Y-%m-%d_%H%M%S") + "_" + re.sub(r"[^\w-]+", "-", path.stem)[:40])
    folder.mkdir(parents=True)
    sf.write(folder / "audio.flac", audio, RATE, subtype="PCM_16")
    shutil.copystat(path, folder / "audio.flac")
    (folder / "meeting.json").write_text(json.dumps({"started": meeting_time(path).isoformat()}), encoding="utf-8")
    return folder


def read_words(audio, model, stage, progress, scored=False):
    rec = recognizer(threads=6, model=model)
    words = []
    for offset, piece in chunks(audio):
        progress(stage, offset / max(len(audio), 1))
        words += words_of(decode(rec, piece), offset / RATE, scored)
    return words


def same_word(a, b, near=0.5):
    """The same spoken word in two readings: the models time it up to about 0.4 s apart."""
    plain = [w["w"].strip(".,?!;:").lower() for w in (a, b)]
    return plain[0] == plain[1] and abs(a["t"] - b["t"]) < near


def fill_gaps(words, other, gap=1.5, pad=0.3, least=3):
    """Keep every word; where there is a silence of gap seconds but the other reading heard speech, add it,
    without the word at either edge when it is the one already there ("So So tell us")."""
    edges = [-1e9, *(w["t"] for w in words), 1e9]
    added = []
    for i, (lo, hi) in enumerate(zip(edges, edges[1:])):
        if hi - lo >= gap:
            heard = [w for w in other if lo + pad < w["t"] < hi - pad]
            if len(heard) >= least:
                if i < len(words) and same_word(heard[-1], words[i]):
                    heard.pop()
                if heard and i > 0 and same_word(heard[0], words[i - 1]):
                    heard.pop(0)
                added += heard
    return sorted(words + added, key=lambda w: w["t"])


def process(folder, speakers=0, progress=lambda *a: None):
    audio = load(folder)
    words = read_words(audio, ASR_NAME, "Writing the transcript", progress)
    model = ASR_NAME
    if FILL and (MODELS / ASR_MODELS[FILL_NAME]).exists():
        words = fill_gaps(words, read_words(audio, FILL_NAME, "Checking for missed words", progress))
        model += "+gaps-from-v2"
    segments, guesses = tell_apart(folder, audio, words, speakers, progress)
    names, guessed = with_guesses({}, guesses)
    save(folder, audio, words, segments, names, model, guessed)
    introduce(folder)
    return render(folder)


def save(folder, audio, words, segments, names, model, guessed=None):
    path = folder / "transcript.json"
    data = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}  # keep the title etc.
    data.update({"seconds": len(audio) / RATE, "model": model, "names": names, "guessed": guessed or {},
                 "turns": turns(words), "segments": segments, "words": words, "tidied": data.get("tidied", 0)})
    tmp = folder / "transcript.json.partial"
    tmp.write_text(json.dumps(data, indent=1), encoding="utf-8")
    tmp.replace(path)


def whisper_words(audio, progress):
    from faster_whisper import WhisperModel

    progress("Loading the more accurate model", 0.0)
    model = WhisperModel(IMPROVE_MODEL, device="cpu", compute_type="int8", cpu_threads=6)
    segments, _ = model.transcribe(
        audio, language="en", beam_size=5, vad_filter=True,
        word_timestamps=True, condition_on_previous_text=False,
    )
    words = []
    for s in segments:
        progress("Improving accuracy", s.end / max(len(audio) / RATE, 1))
        words += [{"t": float(w.start), "end": float(w.end), "w": w.word.strip()}
                  for w in s.words or [] if w.word.strip()]
    return words


def improve(folder, progress=lambda *a: None):
    """Redo the words with Whisper, keeping the speakers and any names already given."""
    audio = load(folder)
    path = folder / "transcript.json"
    old = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    for name in ("transcript.json", "transcript.md"):
        keep = folder / name.replace(".", "-first.")
        if (folder / name).exists() and not keep.exists():
            shutil.copy2(folder / name, keep)
    words = whisper_words(audio, progress)
    if old.get("turns") and not words:
        raise SystemExit("The second model heard nothing; keeping the first transcript.")
    segments, names, guessed = old.get("segments"), old.get("names", {}), old.get("guessed", {})
    if segments is None:  # transcript made before segments were saved
        many = len({t["spk"] for t in old.get("turns", [])}) > 1
        segments, guesses = tell_apart(folder, audio, words, 0 if many or not old else 1, progress)
        names, guessed = with_guesses({}, guesses)
    else:
        label(words, segments)
    save(folder, audio, words, segments, names, IMPROVE_MODEL, guessed)
    return render(folder)


def respeak(folder, people=0, progress=lambda *a: None):
    """Keep the words, sort out the speakers again (for example with the real head count)."""
    audio = load(folder)
    path = folder / "transcript.json"
    old = json.loads(path.read_text(encoding="utf-8"))
    if not old.get("words"):  # transcript from before word times were saved
        return process(folder, people, progress)
    for name in ("transcript.json", "transcript.md"):
        keep = folder / name.replace(".", "-first.")
        if (folder / name).exists() and not keep.exists():
            shutil.copy2(folder / name, keep)
    words = old["words"]
    before = [w["spk"] for w in words]
    segments, prints, spans = speakers.assign_with_prints(normalize(audio), words, VOICE_MODEL, people, progress)
    if tidy_words(words):
        segments = speakers.segments_of(words)
    voicelib.save_prints(folder, prints, spans)
    prints, spans = voicelib.load_prints(folder)  # recognise from the prints as saved, as suggest and learn do
    shared = {}  # (old speaker, new speaker) -> words in common
    for a, w in zip(before, words):
        shared[a, w["spk"]] = shared.get((a, w["spk"]), 0) + 1
    typed = {s: n for s, n in old.get("names", {}).items() if s not in old.get("guessed", {})}
    names, taken = {}, set()
    for (a, b), _ in sorted(shared.items(), key=lambda kv: -kv[1]):
        name = typed.get(str(a))
        if name and name not in taken and str(b) not in names:
            names[str(b)] = name  # a typed name follows the voice that has most of its words
            taken.add(name)
    found = voicelib.voices_in(words, prints, spans)
    unnamed = {s: v for s, v in found.items() if str(s) not in names}
    names, guessed = with_guesses(names, voicelib.recognize(unnamed, skip_names=names.values()))
    save(folder, audio, words, segments, names, old.get("model", ASR_NAME), guessed)
    introduce(folder)
    return render(folder)


def combine(folder, second, people=0, progress=lambda *a: None):
    """Add a second recording of the same meeting (another device elsewhere in the room) and rewrite
    the transcript from both: each stretch's words from the device that heard it better, speakers
    told apart with both devices (see combine.py). Keeps transcript-before-combine.json."""
    path = folder / "transcript.json"
    old = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    a = load(folder)
    progress("Lining up the second recording", 0.0)
    source = audio_in(Path(second), folder)
    b = decode_audio(source)
    if source != Path(second):
        source.unlink()  # unpacked from a .zip just for this
    offset, rate, conf = twomic.align(a, b)
    if conf < twomic.MIN_CONFIDENCE:
        raise SystemExit("The second recording does not seem to be the same meeting (its sound does not line up "
                         f"with this one: match {conf:.2f}).")
    b2 = twomic.warp(b, offset, rate, len(a))
    sf.write(folder / "second.flac", b2, RATE, subtype="PCM_16")
    meta_path = folder / "meeting.json"
    meta = json.loads(meta_path.read_text(encoding="utf-8")) if meta_path.exists() else {}
    meta["second"] = {"file": Path(second).name, "offset": round(offset, 3), "rate": rate, "match": round(conf, 3)}
    meta_path.write_text(json.dumps(meta), encoding="utf-8")
    if path.exists() and not (folder / "transcript-before-combine.json").exists():
        shutil.copy2(path, folder / "transcript-before-combine.json")
    first = folder / "transcript-before-corrections.json"
    corrected = twomic.corrections(old.get("words") or [], json.loads(first.read_text(encoding="utf-8")).get("words") or []) \
        if first.exists() else []
    # both read again with how sure the model is of each word (the saved words do not keep that)
    words_a = read_words(a, ASR_NAME, "Reading this recording again", progress, scored=True)
    words_b = read_words(b2, ASR_NAME, "Reading the second recording", progress, scored=True)
    if FILL and (MODELS / ASR_MODELS[FILL_NAME]).exists():
        words_a = fill_gaps(words_a, read_words(a, FILL_NAME, "Checking this recording for missed words",
                                                progress, scored=True))
        words_b = fill_gaps(words_b, read_words(b2, FILL_NAME, "Checking the second recording for missed words",
                                                progress, scored=True))
    words = [{k: v for k, v in w.items() if k not in ("src", "lp", "kept")}
             for w in twomic.fuse_stretches(twomic.keep_corrections(words_a, corrected), words_b, a, b2)]
    na, nb = normalize(a), normalize(b2)
    pa, spans = speakers.embed(na, words, VOICE_MODEL, lambda st, f: progress("Telling speakers apart", f / 2))
    pb, _ = speakers.embed(nb, words, VOICE_MODEL, lambda st, f: progress("Telling speakers apart", 0.5 + f / 2))
    la, lb = twomic.level_db(a, spans), twomic.level_db(b2, spans)
    x, threshold = twomic.features(pa, pb, la, lb)
    keep, speakers.THRESHOLD = speakers.THRESHOLD, threshold
    try:
        found = speakers.per_word(words, spans, speakers.group(x, spans, people))
    finally:
        speakers.THRESHOLD = keep
    number = {s: i for i, s in enumerate(dict.fromkeys(found.tolist()))}
    for w, s in zip(words, found.tolist()):
        w["spk"] = number[s]
    tidy_words(words)
    segments = speakers.segments_of(words)
    prints = np.where((la >= lb)[:, None], pa, pb)  # each stretch's voice as the nearer device heard it
    voicelib.save_prints(folder, prints, spans)
    prints, spans = voicelib.load_prints(folder)  # recognise from the prints as saved, as suggest and learn do
    # names typed before follow the voice that has most of their words (matched by time)
    typed = {s: n for s, n in old.get("names", {}).items() if s not in old.get("guessed", {})}
    names, taken = {}, set()
    if typed and old.get("words"):
        ot = np.array([w["t"] for w in old["words"]])
        shared = {}
        for w in words:
            i = int(np.clip(np.searchsorted(ot, w["t"]), 0, len(ot) - 1))
            j = i if i == 0 or abs(ot[i] - w["t"]) <= abs(ot[i - 1] - w["t"]) else i - 1
            if abs(ot[j] - w["t"]) < 0.5:
                key = (old["words"][j]["spk"], w["spk"])
                shared[key] = shared.get(key, 0) + 1
        for (a_spk, b_spk), _ in sorted(shared.items(), key=lambda kv: -kv[1]):
            name = typed.get(str(a_spk))
            if name and name not in taken and str(b_spk) not in names:
                names[str(b_spk)] = name
                taken.add(name)
    found_voices = voicelib.voices_in(words, prints, spans)
    unnamed = {s: v for s, v in found_voices.items() if str(s) not in names}
    names, guessed = with_guesses(names, voicelib.recognize(unnamed, skip_names=names.values()))
    model = (old.get("model") or ASR_NAME) + "+second-recording"
    save(folder, a, words, segments, names, model, guessed)
    introduce(folder)
    return render(folder)


def learn(folder, progress=lambda *a: None):
    """Teach the voice library the names typed or confirmed in this meeting.

    Naming several people quickly starts several of these at once: they take turns (a lock per
    meeting) and each reads the names only when it is its turn, so the last one has the latest."""
    with portable.locked(folder / ".learn.lock"):
        data = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
        if voicelib.load_prints(folder) is None and data.get("words"):  # meeting from before the library
            audio = load(folder)
            prints, spans = speakers.embed(normalize(audio), data["words"], VOICE_MODEL, progress)
            voicelib.save_prints(folder, prints, spans)
            data = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))  # names typed meanwhile
        learned = voicelib.learn(folder, data)
    print(f"LEARNED\t{', '.join(learned) or '-'}", flush=True)
    return folder / "transcript.md"


def suggest(folder, progress=lambda *a: None):
    """Name the unnamed voices the library knows, as suggestions ("?"). Speakers and typed names stay."""
    with portable.locked(folder / ".learn.lock"):
        data = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
        if not data.get("words"):
            return None
        if voicelib.load_prints(folder) is None:
            prints, spans = speakers.embed(normalize(load(folder)), data["words"], VOICE_MODEL, progress)
            voicelib.save_prints(folder, prints, spans)
        prints, spans = voicelib.load_prints(folder)
        data = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))  # names typed meanwhile
        guessed = data.get("guessed", {})
        typed = {s: n for s, n in data.get("names", {}).items() if s not in guessed}
        found = voicelib.voices_in(data["words"], prints, spans)
        unnamed = {s: v for s, v in found.items() if str(s) not in typed}
        names, guessed = with_guesses(typed, voicelib.recognize(unnamed, skip_names=typed.values()))
        trial = dict(data, names=dict(names), guessed=dict(guessed))
        apply_intros(trial, prints, spans)  # then introductions name the unnamed ones left
        names, guessed = trial["names"], trial["guessed"]
        new = [names[s] for s in guessed if data.get("names", {}).get(s) != names[s]]
        if (names != data.get("names", {}) or guessed != data.get("guessed", {})
                or trial["introduced"] != data.get("introduced", {})):  # leave untouched otherwise
            data["names"], data["guessed"], data["introduced"] = names, guessed, trial["introduced"]
            tmp = folder / "transcript.json.partial"
            tmp.write_text(json.dumps(data, indent=1), encoding="utf-8")
            tmp.replace(folder / "transcript.json")
            render(folder)
    print(f"SUGGESTED\t{folder.name}\t{', '.join(new) or '-'}", flush=True)
    return folder / "transcript.md"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("folder", nargs="?", type=Path)
    ap.add_argument("--import", dest="source", type=Path)
    ap.add_argument("--speakers", type=int, default=0)
    ap.add_argument("--improve", type=Path)
    ap.add_argument("--respeak", type=Path)
    ap.add_argument("--learn", type=Path)
    ap.add_argument("--suggest", type=Path, help="a meeting folder, or 'all'")
    ap.add_argument("--tidy", type=Path, help="a meeting folder, or 'all': give short scraps back (tidy.py)")
    ap.add_argument("--combine", nargs=2, type=Path, metavar=("FOLDER", "SECOND_RECORDING"),
                    help="add a second recording of the same meeting and rewrite the transcript from both")
    args = ap.parse_args()

    def progress(stage, frac):
        print(f"PROGRESS\t{stage}\t{frac:.2f}", flush=True)

    if args.improve:
        out = improve(args.improve.resolve(), progress)
    elif args.suggest:
        folders = (sorted(p for p in NOTES.iterdir() if (p / "transcript.json").exists())
                   if str(args.suggest) == "all" else [args.suggest.resolve()])
        for i, f in enumerate(folders):
            progress("Finding known voices", i / len(folders))
            suggest(f, lambda _stage, frac, i=i: progress("Finding known voices", (i + frac) / len(folders)))
        out = NOTES
    elif args.tidy:
        folders = (sorted(p for p in NOTES.iterdir() if (p / "transcript.json").exists())
                   if str(args.tidy) == "all" else [args.tidy.resolve()])
        for i, f in enumerate(folders):
            progress("Tidying short bits", i / len(folders))
            tidy_meeting(f)
        out = NOTES if str(args.tidy) == "all" else folders[0] / "transcript.md"
    elif args.learn:
        out = learn(args.learn.resolve(), progress)
    elif args.respeak:
        with portable.working(args.respeak, "speakers"):
            out = respeak(args.respeak.resolve(), args.speakers, progress)
    elif args.combine:
        out = combine(args.combine[0].resolve(), args.combine[1].resolve(), args.speakers, progress)
    else:
        folder = import_file(args.source) if args.source else args.folder
        if not folder:
            ap.error("give a meeting folder or --import <file>")
        with portable.working(folder):
            out = process(folder.resolve(), args.speakers, progress)
    print(f"DONE\t{out}", flush=True)


if __name__ == "__main__":
    sys.exit(main())
