"""engine.chunks and engine.normalize are specified exactly, so the Flutter app (Dart) and the iPad
(Swift) cut and level a recording identically. This writes the shared golden file the Dart tests
read (flutter_app/test/fixtures/exact_engine.json) and checks it is current.

    python tests/test_exact_engine.py          check
    python tests/test_exact_engine.py --write  regenerate the golden file
"""
import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import engine  # noqa: E402

RATE = 16000
GOLDEN = Path(__file__).resolve().parent.parent / "flutter_app/test/fixtures/exact_engine.json"


def signal(seconds):
    """The deterministic signal of flutter_app/test/engine_test.dart."""
    q = np.zeros(seconds * RATE, np.int16)
    x = 12345
    for i in range(len(q)):
        x = (1103515245 * x + 12345) & 0x7FFFFFFF
        noise = ((x >> 16) & 0x7FFF) - 16384
        t = i % (25 * RATE)
        quiet = 21 * RATE <= t < 21 * RATE + 3200
        loud = (i // RATE) % 7 == 3
        q[i] = int(noise / 1000) if quiet else (noise if loud else int(noise / 8))
    return q


def golden():
    q = signal(95)
    audio = q.astype(np.float32) / 32768
    return {"cuts": [int(o) for o, _ in engine.chunks(audio)],
            "normalized_first": [float(v) for v in engine.normalize(audio[: 4 * RATE])[:2000]]}


if __name__ == "__main__":
    data = golden()
    if "--write" in sys.argv:
        GOLDEN.write_text(json.dumps(data), encoding="utf-8")
        print("wrote", GOLDEN, data["cuts"])
    else:
        assert json.loads(GOLDEN.read_text(encoding="utf-8")) == data, "golden file is stale: run with --write"
        print("ok", data["cuts"])
