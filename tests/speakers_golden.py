"""Python's "who said what" on one recording, written out for the Flutter app's conformance check
(flutter_app/tool/speakers_check.dart runs the Dart port on the same words and compares).

    python tests/speakers_golden.py <audio.wav|flac> <words.json> <people> <out.json>
    python tests/speakers_golden.py --fixture   (rewrite flutter_app/test/fixtures/speakers.json)

words.json is a transcript.json or bench file ({"words": [...]}) or a bare list of words; only
t, end and w are used. The output holds those words, the speaker Python gives each one, the voice
prints and spans, which runs found the voices and how they were grouped, and the timings.
"""
import json
import sys
import time
from pathlib import Path

import numpy as np
import soundfile as sf

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import engine  # noqa: E402
import speakers  # noqa: E402


def main(audio_path, words_path, people, out_path):
    data = json.loads(Path(words_path).read_text(encoding="utf-8"))
    words = [{"t": w["t"], "end": w["end"], "w": w["w"]} for w in (data["words"] if isinstance(data, dict) else data)]
    audio, rate = sf.read(audio_path, dtype="float32")
    assert rate == speakers.RATE
    if audio.ndim > 1:
        audio = audio[:, 0]

    trace = {}
    real_fcluster, real_centers = speakers.fcluster, speakers.centers

    def fcluster(tree, t, criterion):
        lab = real_fcluster(tree, t, criterion=criterion)
        if criterion == "distance":
            trace["first_cut"] = lab.tolist()
        return lab

    def centers(x, lab, weight, ids):
        trace["final_lab"] = np.asarray(lab).tolist()  # the last call has the final grouping
        return real_centers(x, lab, weight, ids)

    speakers.fcluster, speakers.centers = fcluster, centers
    timing = {}
    start = time.perf_counter()
    level = engine.normalize(audio)
    timing["normalize"] = time.perf_counter() - start
    start = time.perf_counter()
    x, spans = speakers.embed(level, words, engine.VOICE_MODEL, lambda *a: None)
    timing["embed"] = time.perf_counter() - start
    sim = None
    start = time.perf_counter()
    if people != 1:
        sim = speakers.group(x, spans, people)
    timing["group"] = time.perf_counter() - start
    start = time.perf_counter()
    found = np.zeros(len(words), int) if people == 1 else speakers.per_word(words, spans, sim)
    timing["per_word"] = time.perf_counter() - start
    number = {s: i for i, s in enumerate(dict.fromkeys(found.tolist()))}
    for w, s in zip(words, found.tolist()):
        w["spk"] = number[s]
    seconds = spans[:, 1] - spans[:, 0]
    use = seconds >= speakers.MIN_LONG
    if use.sum() < 2:
        use = np.ones(len(x), bool)
    out = {
        "people": people, "words": words, "prints": x.tolist(), "spans": spans.tolist(),
        "used": np.flatnonzero(use).tolist(), "first_cut": trace.get("first_cut"),
        "final_lab": trace.get("final_lab"), "sim": None if sim is None else sim.tolist(),
        "segments": speakers.segments_of(words), "timing": timing,
    }
    Path(out_path).write_text(json.dumps(out), encoding="utf-8")
    print(f"python: {len(words)} words, {len(x)} runs, {len(set(number.values()))} speakers; "
          f"embed {timing['embed']:.1f} s, group {timing['group']:.2f} s, per_word {timing['per_word']:.2f} s")


def fixture():
    """Small known answers for flutter_app/test/speakers_test.dart (no voice model needed)."""
    import ctypes
    from scipy.cluster.hierarchy import fcluster, linkage
    from scipy.spatial.distance import pdist

    rng = np.random.default_rng(20261205)
    libm = ctypes.CDLL("libm.so.6")
    libm.fma.restype = ctypes.c_double
    libm.fma.argtypes = [ctypes.c_double] * 3

    def words_at(spec):
        """spec: (gap before, length, text) per word."""
        out, t = [], 0.0
        for gap, length, text in spec:
            t += gap
            out.append({"t": round(t, 2), "end": round(t + length, 2), "w": text})
            t += length
        return out

    words = words_at([(0.0, 0.3, "So"), (0.1, 0.3, "we"), (0.1, 0.4, "start."), (0.2, 0.3, "Yes"),
                      (0.5, 0.3, "I"), (0.1, 0.3, "think"), (0.1, 0.5, "so?"), (0.9, 0.3, "Well"),
                      *[(0.1, 0.3, "and") for _ in range(30)], (0.1, 0.3, "then!"), (0.3, 0.3, "Okay"),
                      (0.65, 0.3, "right"), (0.1, 0.3, "now"), (2.0, 0.4, "later"), (0.1, 0.3, "on")])
    # tied distances: several merges at the same height
    tied = np.array([1, 4, 4, 5, 6, 6, 7, 4, 4, 5, 6, 6, 7, 1, 5, 6, 6, 7, 5, 6, 6, 7, 2, 2, 7, 2, 7, 7], float)
    zt = linkage(tied, method="average")
    centres = rng.standard_normal((3, 192))
    pts = np.concatenate([c + rng.standard_normal((6, 192)) * s for c, s in zip(centres, (0.6, 0.9, 1.4))])
    pts = pts / np.linalg.norm(pts, axis=1, keepdims=True)
    order = rng.permutation(len(pts))
    pts = pts[order]
    zr = linkage(pts, method="average", metric="cosine")
    sums = [rng.standard_normal(n) * 10 ** rng.uniform(-3, 3, n) for n in (1, 5, 7, 8, 9, 15, 16, 127, 128, 129, 300, 1000)]
    triples = [tuple(rng.standard_normal(3) * 10 ** rng.uniform(-3, 3, 3)) for _ in range(300)]
    for _ in range(300):  # products that nearly cancel c, and halfway cases
        a, b = rng.standard_normal(2)
        p = a * b
        triples.append((a, b, -p))
        triples.append((a, b, -p * (1 + 2.0 ** -52)))
        triples.append((a, b, float(np.nextafter(-p, 0)) * 2.0 ** -int(rng.integers(0, 60))))
    for k in range(1, 27):
        a = 1.0 + 2.0 ** -k
        triples.append((a, a, -1.0))
        triples.append((a, -a, 1.0 + 2.0 ** -(k + 1)))
        triples.append((1.0 + 2.0 ** -26, 1.0 - 2.0 ** -27, 2.0 ** -k))
    # per_word / presence on hand-made words and similarities
    runs = speakers.units(words)
    spans = np.array([(words[r[0]]["t"] - 0.1, words[r[-1]]["end"] + 0.2) for r in runs])
    sim = rng.uniform(-0.2, 0.9, (len(runs), 3))
    t = np.array([(w["t"] + w["end"]) / 2 for w in words])
    who = np.array([0, 0, 1, 0, 0, 2, 2, 0, 1, 1, 0, 0, 0, 1, 0, 0, 2, 2, 2, 0] + [0] * (len(words) - 20))
    spk_words = [dict(w, spk=int(s)) for w, s in zip(words, [0, 0, 0, 1, 1, 1, 1, 0, 0] + [2] * (len(words) - 9))]
    group_spans = np.cumsum(rng.uniform(0.3, 4.0, (len(pts), 2)), axis=0)
    group_spans[:, 1] = group_spans[:, 0] + rng.uniform(0.3, 4.0, len(pts))
    near_sorted = np.sort(rng.uniform(0, 100, 301))
    for j in rng.choice(300, 40, replace=False):  # word mid-times are sometimes a hair out of order
        near_sorted[j], near_sorted[j + 1] = near_sorted[j + 1], near_sorted[j] - rng.uniform(0, 2)
    keys = np.sort(rng.uniform(-5, 105, 400))
    out = {
        "search_arr": near_sorted.tolist(), "search_keys": keys.tolist(),
        "search_left": [np.searchsorted(near_sorted, [a, b]).tolist() for a, b in zip(keys[::2], keys[1::2])],
        "words": words,
        "units": runs, "units_long": speakers.units(words, gap=0.7, longest=30),
        "tied_condensed": tied.tolist(), "tied_z": zt.tolist(),
        "tied_distance_2_5": fcluster(zt, 2.5, criterion="distance").tolist(),
        "tied_maxclust": {n: fcluster(zt, n, criterion="maxclust").tolist() for n in range(1, 9)},
        "points": pts.tolist(), "points_pdist": pdist(pts, "cosine").tolist(), "points_z": zr.tolist(),
        "points_distance_0_8": fcluster(zr, 0.8, criterion="distance").tolist(),
        "points_distance_0_5": fcluster(zr, 0.5, criterion="distance").tolist(),
        "points_maxclust": {n: fcluster(zr, n, criterion="maxclust").tolist() for n in range(2, 7)},
        "group_spans": group_spans.tolist(),
        "group_0": speakers.group(pts, group_spans, 0).tolist(),
        "group_2": speakers.group(pts, group_spans, 2).tolist(),
        "group_5": speakers.group(pts, group_spans, 5).tolist(),
        "sums": [{"a": a.tolist(), "sum": float(a.sum())} for a in sums],
        "dots": [{"v": v.tolist(), "dot": float(v.dot(v))} for v in rng.standard_normal((5, 192))],
        "fma": [[a, b, c, libm.fma(a, b, c)] for a, b, c in triples],
        "spans": spans.tolist(), "sim": sim.tolist(),
        "presence": speakers.presence(spans, sim, t).tolist(),
        "per_word": speakers.per_word(words, spans, sim).tolist(),
        "smooth_in": who.tolist(), "smooth_out": speakers.smooth(words, who.copy()).tolist(),
        "spk_words": spk_words, "segments": speakers.segments_of(spk_words),
    }
    path = Path(__file__).resolve().parent.parent / "flutter_app/test/fixtures/speakers.json"
    path.write_text(json.dumps(out), encoding="utf-8")
    print(f"wrote {path}")


if __name__ == "__main__":
    if sys.argv[1:] == ["--fixture"]:
        fixture()
    else:
        main(sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4])
