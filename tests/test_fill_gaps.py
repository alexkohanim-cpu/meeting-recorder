"""Joining the two speech models' readings (engine.fill_gaps). flutter_app/test/fill_gaps_test.dart
checks the Dart port against the same cases."""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import engine  # noqa: E402


def test_cases():
    for case in json.loads((ROOT / "flutter_app/test/fixtures/fill_gaps.json").read_text(encoding="utf-8")):
        words, other = ([{"t": t, "end": t + 0.08, "w": w} for t, w in case[k]] for k in ("words", "other"))
        assert " ".join(w["w"] for w in engine.fill_gaps(words, other)) == case["want"], case["name"]
