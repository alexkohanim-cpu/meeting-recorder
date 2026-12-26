"""combine.fuse_stretches: which reading's words each stretch of speech keeps.
flutter_app/test/combine_test.dart checks the Dart port on the same input and expects the same words."""
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import combine  # noqa: E402


def audio():
    """5 s of a square wave at 0.1, the same in both recordings except 4.0-4.5 s, 10 dB louder on b."""
    a = np.where((np.arange(5 * 16000) // 40) % 2 == 0, 0.1, -0.1).astype(np.float32)
    b = a.copy()
    b[4 * 16000:int(4.5 * 16000)] *= np.float32(3.1622777)
    return a, b


def w(t, word, lp):
    return {"t": t, "end": t + 0.08, "w": word, "lp": lp}


A = [w(0.0, "a1", -0.1), w(0.2, "a2", -0.1),                    # a surer: a
     w(1.0, "ten", -0.6), w(1.2, "seconds", -0.2),               # b surer: b
     w(2.0, "a5", -0.01),                                        # b heard 3 more words: b
     w(3.0, "a6", -0.3), w(3.2, "a7", -0.3),                     # b heard nothing: a
     w(4.0, "a8", -0.2), w(4.2, "a9", -0.2)]                     # same, b 10 dB louder: b
B = [w(0.0, "b1", -0.5), w(0.2, "b2", -0.5),
     w(1.0, "ninety", -0.05), w(1.2, "seconds", -0.05),
     w(2.0, "b5", -0.15), w(2.1, "b6", -0.15), w(2.2, "b7", -0.15), w(2.3, "b8", -0.15),
     w(4.0, "b9", -0.2), w(4.2, "b10", -0.2)]
EXPECTED = ["a1", "a2", "ninety", "seconds", "b5", "b6", "b7", "b8", "a6", "a7", "b9", "b10"]


def test_stretches():
    assert combine.stretches(A, B) == [[0.0, 0.28], [1.0, 1.28], [2.0, 2.38], [3.0, 3.2800000000000002],
                                       [4.0, 4.28]]


def test_fuse_stretches():
    a, b = audio()
    out = combine.fuse_stretches(A, B, a, b)
    assert [x["w"] for x in out] == EXPECTED
    assert [x["src"] for x in out] == ["a", "a", "b", "b", "b", "b", "b", "b", "a", "a", "b", "b"]


def test_words_corrected_by_hand_stay():
    a, b = audio()
    heard = [{k: v for k, v in x.items() if k != "lp"} for x in A]
    saved = [dict(x, w="twenty") if x["w"] == "ten" else x for x in heard]
    corrected = combine.corrections(saved, heard)
    assert [x["w"] for x in corrected] == ["twenty"]
    out = combine.fuse_stretches(combine.keep_corrections(A, corrected), B, a, b)
    assert [x["w"] for x in out] == ["twenty" if x == "ninety" else x for x in EXPECTED]


def test_nothing_heard():
    a, b = audio()
    assert combine.fuse_stretches([], [], a, b) == []
