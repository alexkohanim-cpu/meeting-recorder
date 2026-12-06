"""What soundfile reads from each FLAC recording, for the Flutter app's FLAC decoder check
(flutter_app/tool/flac_check.dart decodes the same files in Dart and compares).

    python tests/flac_golden.py <out.json> [file.flac ...]   (default: ~/Documents/meeting-notes/*/audio.flac)
    python tests/flac_golden.py --fixtures                   (rewrite flutter_app/test/fixtures/flac/)

The output holds, per file, the sample count, rate and the SHA-256 of the first channel as
little-endian int16 (soundfile's dtype="int16", as engine.py reads it) -- never the samples.
--fixtures writes small synthetic FLAC files (no real meetings) with the samples soundfile reads
back from them: .s16 is every channel interleaved as int16 (what dtype="int16" gives), and for
sample sizes other than 16 bits .s32 is the same as int32 (left-justified, as soundfile gives it).
"""
import hashlib
import json
import sys
from pathlib import Path

import numpy as np
import soundfile as sf

FIXTURES = Path(__file__).resolve().parent.parent / "flutter_app" / "test" / "fixtures" / "flac"


def golden(out_path, paths):
    if not paths:
        paths = sorted(str(p) for p in Path.home().glob("Documents/meeting-notes/*/audio.flac"))
    rows = []
    for path in paths:
        audio, rate = sf.read(path, dtype="int16", always_2d=True)
        first = np.ascontiguousarray(audio[:, 0]).astype("<i2")
        rows.append({"path": path, "n": int(first.size), "rate": int(rate),
                     "sha256": hashlib.sha256(first.tobytes()).hexdigest()})
        print(f"{len(rows)}/{len(paths)} {first.size / rate / 60:.1f} min", flush=True)
    Path(out_path).write_text(json.dumps(rows, indent=1))


def fixtures():
    FIXTURES.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(20261205)
    rate = 16000
    t = np.arange(rate // 2) / rate
    tone = 0.5 * np.sin(2 * np.pi * 440 * t) + 0.2 * np.sin(2 * np.pi * 1250 * t + 1)
    chirp = 0.6 * np.sin(2 * np.pi * (200 + 1500 * t) * t)
    cases = {
        # name: (float signal or int16 array, subtype)
        "silence": (np.zeros(6000), "PCM_16"),
        "noise": (rng.uniform(-1, 1, 9000), "PCM_16"),
        "tone": (tone, "PCM_16"),
        "odd_length": (chirp[:7777] * np.linspace(0, 1, 7777), "PCM_16"),
        "quiet_steps": (np.repeat(rng.integers(-3, 4, 40), 211) * 256 / 32768, "PCM_16"),  # wasted bits
        "stereo": (np.stack([tone[:5001], 0.8 * tone[:5001] + 0.05 * rng.standard_normal(5001)], 1), "PCM_16"),
        "stereo_apart": (np.stack([chirp[:6000], rng.uniform(-0.9, 0.9, 6000)], 1), "PCM_16"),
        "mid_side": (np.stack([tone[:6000] + chirp[:6000] * 0.4, tone[:6000] - chirp[:6000] * 0.4], 1) * 0.6
                     + 0.02 * rng.standard_normal((6000, 1)), "PCM_16"),
        "mid_side_fixed": (np.stack([tone[:6000] + 0.02 * (d := rng.standard_normal(6000)), tone[:6000] - 0.02 * d], 1) * 0.6,
                           "PCM_16"),
        "deep24": (0.7 * chirp[:6001] + 1e-4 * rng.standard_normal(6001), "PCM_24"),
        "stereo24": (np.stack([tone[:5000], -chirp[:5000]], 1) * 0.9, "PCM_24"),
        "byte8": (0.7 * tone[:4000], "PCM_S8"),
        "tiny": (tone[:3], "PCM_16"),
    }
    for name, (x, subtype) in cases.items():
        path = FIXTURES / f"{name}.flac"
        sf.write(path, np.clip(x, -1, 1 - 2 ** -23), rate, subtype=subtype, format="FLAC")
        for old in FIXTURES.glob(f"{name}.s*"):
            old.unlink()
        s16, _ = sf.read(path, dtype="int16", always_2d=True)
        s16.astype("<i2").tofile(FIXTURES / f"{name}.s16")
        if subtype != "PCM_16":
            s32, _ = sf.read(path, dtype="int32", always_2d=True)
            s32.astype("<i4").tofile(FIXTURES / f"{name}.s32")
        print(name, path.stat().st_size, "bytes", s16.shape)


if __name__ == "__main__":
    if sys.argv[1:] == ["--fixtures"]:
        fixtures()
    else:
        golden(sys.argv[1], sys.argv[2:])
