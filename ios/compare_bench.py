"""Compare the iPad's transcription with this computer's on the same recording.

    python ios/compare_bench.py run <recording folder> [--threads 4]     this computer's words pass
    python ios/compare_bench.py compare <recording folder>               iPad result(s) vs this computer's

A recording folder is the iPad's: audio.wav (16 kHz mono) and meeting.json. "run" writes
bench-<host>-t<threads>.json beside it with the same fields the iPad writes (bench-ipad-t<n>.json),
using engine.py's own recognizer, chunks, normalize, decode and words_of, and TitaNet prints of the
same fixed windows (5 s every 10 s, at most 8; Bench.windows in Transcriber.swift).
"""
import argparse
import difflib
import json
import platform
import sys
import time
from datetime import datetime
from pathlib import Path

import numpy as np
import soundfile as sf

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import engine  # noqa: E402
import sherpa_onnx  # noqa: E402


def windows(seconds):
    out, t = [], 10.0
    while t < seconds - 5 and len(out) < 8:
        out.append([t, t + 5])
        t += 10
    return out


def run(folder, threads):
    audio, rate = sf.read(folder / "audio.wav", dtype="float32")
    assert rate == engine.RATE
    seconds = len(audio) / rate
    clock = time.perf_counter()
    rec = engine.recognizer(threads=threads)
    load = time.perf_counter() - clock
    clock = time.perf_counter()
    words = []
    for offset, piece in engine.chunks(audio):
        words += engine.words_of(engine.decode(rec, piece), offset / rate)
    took = time.perf_counter() - clock
    clock = time.perf_counter()
    ex = sherpa_onnx.SpeakerEmbeddingExtractor(
        sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=str(engine.VOICE_MODEL), num_threads=threads))
    prints = []
    wins = windows(seconds)
    for a, b in wins:
        stream = ex.create_stream()
        stream.accept_waveform(rate, engine.normalize(audio[int(a * rate):int(b * rate)]))
        stream.input_finished()
        v = np.array(ex.compute(stream))
        prints.append((v / (np.linalg.norm(v) + 1e-9)).tolist())
    result = {"device": platform.node(), "model": engine.ASR_NAME, "threads": threads, "audio_seconds": seconds,
              "load_seconds": load, "words_seconds": took, "prints_seconds": time.perf_counter() - clock,
              "background": "foreground", "finished": True, "words": words, "print_windows": wins,
              "prints": prints, "when": datetime.now().isoformat(timespec="seconds")}
    out = folder / f"bench-{platform.node()}-t{threads}.json"
    out.write_text(json.dumps(result, indent=1), encoding="utf-8")
    print(f"{platform.node()}: {seconds:.0f} s of audio, words in {took:.1f} s ({seconds / took:.1f}x real time), "
          f"load {load:.1f} s, {len(words)} words -> {out.name}")


def compare(folder):
    mine = sorted(p for p in folder.glob("bench-*.json") if not p.name.startswith("bench-ipad-"))
    ipads = sorted(folder.glob("bench-ipad-*.json"))
    if not mine or not ipads:
        sys.exit("Need bench-ipad-*.json (from the iPad) and a computer run (ios/compare_bench.py run).")
    base = json.loads(mine[-1].read_text())
    print(f"computer {base['device']} t{base['threads']}: {base['audio_seconds']:.0f} s audio, words "
          f"{base['words_seconds']:.1f} s ({base['audio_seconds'] / base['words_seconds']:.1f}x), "
          f"load {base['load_seconds']:.1f} s, {len(base['words'])} words")
    a = [w["w"] for w in base["words"]]
    for p in ipads:
        r = json.loads(p.read_text())
        b = [w["w"] for w in r["words"]]
        sm = difflib.SequenceMatcher(a=a, b=b, autojunk=False)
        same = sum(m.size for m in sm.get_matching_blocks())
        times = [abs(base["words"][m.a + k]["t"] - r["words"][m.b + k]["t"])
                 for m in sm.get_matching_blocks() for k in range(m.size)]
        cos = [float(np.dot(x, y)) for x, y in zip(base["prints"], r["prints"])]
        speed = r["audio_seconds"] / r["words_seconds"] if r["words_seconds"] else 0
        print(f"iPad t{r['threads']} ({r['background']}{'' if r['finished'] else ', STOPPED EARLY'}): words "
              f"{r['words_seconds']:.1f} s ({speed:.1f}x real time, {base['words_seconds'] / r['words_seconds']:.2f}x "
              f"the computer), load {r['load_seconds']:.1f} s, {len(b)} words")
        print(f"  same words: {same}/{max(len(a), len(b))} ({same / max(len(a), len(b), 1):.2%}); "
              f"word times differ by max {max(times, default=0):.3f} s")
        print(f"  voice prints: cosine min {min(cos, default=0):.4f}, mean {np.mean(cos) if cos else 0:.4f} "
              f"over {len(cos)} windows (the voice library matches at 0.62)")
        for tag, i1, i2, j1, j2 in sm.get_opcodes():
            if tag != "equal":
                print(f"  {tag} at {base['words'][min(i1, len(a) - 1)]['t']:.1f} s: "
                      f"computer {' '.join(a[i1:i2])!r} / iPad {' '.join(b[j1:j2])!r}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("action", choices=["run", "compare"])
    ap.add_argument("folder", type=Path)
    ap.add_argument("--threads", type=int, default=4)
    args = ap.parse_args()
    run(args.folder, args.threads) if args.action == "run" else compare(args.folder)


if __name__ == "__main__":
    main()
