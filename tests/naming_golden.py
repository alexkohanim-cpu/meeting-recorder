"""Golden data for the Flutter port of naming and tidying (flutter_app/lib/engine/voices.dart,
tidy.dart, intros.dart, naming.dart): the same steps run by the Python app, for the Dart side to match.

    python tests/naming_golden.py --units flutter_app/test/fixtures/naming_units.json
        small made-up cases for the Dart unit tests (no real meetings or names)

    python tests/naming_golden.py --work DIR --voices LIB --meeting FOLDER [--meeting FOLDER ...]
        copies the meetings and the voice library into DIR, runs the Python app on DIR/py, leaves
        identical untouched copies in DIR/dart and the results of the pure steps in DIR/golden.json.
        Then:  cd flutter_app && dart run tool/naming_check.dart DIR
        and:   python tests/naming_golden.py --check-npz DIR   (numpy reads what Dart wrote)

Only copies are written; the meetings and the library given are read.
"""
import argparse
import contextlib
import io
import json
import os
import shutil
import sys
from datetime import datetime
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

import intros  # noqa: E402
import tidy  # noqa: E402
import voices  # noqa: E402

NOW = datetime(2026, 12, 5, 12, 0, 0)
COMPUTER = "conformance"
MEETING_FILES = ("transcript.json", "transcript-before-tidy.json", "voiceprints.npz", "transcript.md", "meeting.json")


class FixedTime(datetime):
    @classmethod
    def now(cls, tz=None):
        return NOW


class StableArgsort:
    """numpy, except argsort keeps ties in order (kind="stable") as the Dart port does."""

    def __getattr__(self, name):
        return getattr(np, name)

    @staticmethod
    def argsort(a, *args, **kwargs):
        return np.argsort(a, kind="stable")


def f(x):
    return float(x)


# ---------------------------------------------------------------- unit fixtures (made-up data)

def units(out):
    rng = np.random.default_rng(20261205)
    f32 = np.float32
    u = {}
    floats = [0.0, -0.0, 1.0, 12.0, 0.1, 1e-5, 1.5e-5, 0.0001, 0.00012, 1e16, 1e15, 123456789012345678.0, 1e22,
              5e-324, 1.7976931348623157e308, -2.5, 3.14159, 100.0, 0.30000000000000004]
    floats += [float(x) for x in rng.standard_normal(200) * 10.0 ** rng.integers(-8, 18, 200)]
    floats += [float(f32(x)) for x in rng.standard_normal(200)]
    u["repr"] = [[x, repr(x)] for x in floats]
    rounds = []
    for x in [0.0625, 0.1875, -0.0625, 0.25, 0.75, 2.5, 1.0005, 0.125, 0.375, 1.15, 2.675, 0.6215, -0.25, 0.05]:
        for n in (1, 2, 3):
            rounds.append([x, n, round(x, n)])
    for x in rng.standard_normal(300):
        n = int(rng.integers(0, 6))
        rounds.append([float(x), n, round(float(x), n)])
    u["round"] = rounds
    a = (rng.standard_normal(500) * rng.choice([0.001, 1, 50], 500)).astype(f32)
    u["np_round32"] = [[f(x), n, f(np.round(np.array([x], f32), n)[0])] for x in a for n in (2, 4, 5)]
    obj = {"b": [1, 2.5, -0.0, 1e-7, True, False, None], "a": "Zoë \"q\" \\ \n\t\x01\x7f€😀", "e": {}, "l": [],
           "n": {"x": [[]], "y": {"z": 1}}}
    u["dumps"] = {"obj": obj, "compact": json.dumps(obj), "indent1": json.dumps(obj, indent=1)}
    texts = ["  a  b\tc\n", "", "x", " a b\x1c", "a﻿b", " , hi! ", "…well-"]
    u["split"] = [[t, t.split(), t.split(" "), t.strip(), t.strip(".,?!;:\"'…-")] for t in texts]
    sums = []
    for n in list(range(1, 20)) + [64, 127, 128, 129, 192, 255, 256, 300, 1000, 2047]:
        x = (rng.standard_normal(n) * rng.uniform(0.01, 100)).astype(f32)
        sums.append([x.tolist(), f(np.add.reduce(x))])
    u["sum32"] = sums
    dots = []
    for n in (192, 32, 64, 200, 7):
        for _ in range(2):
            x = rng.standard_normal(n).astype(f32)
            y = rng.standard_normal(n).astype(f32)
            xd, yd = x.astype(np.float64), rng.standard_normal(n)
            dots.append({"x": x.tolist(), "y": y.tolist(), "sdot": f(x @ y), "yd": yd.tolist(), "ddot": f(xd @ yd)})
    u["dots"] = dots
    gemv = []
    for k in (1, 2, 3, 5, 6, 7):
        m = rng.standard_normal((k, 192)).astype(f32)
        x = rng.standard_normal(192).astype(f32)
        gemv.append({"m": m.tolist(), "x": x.tolist(), "out": (m @ x).tolist()})
    u["sgemv"] = gemv
    units_ = []
    for _ in range(3):
        v = (rng.standard_normal(192) * 3).astype(f32)
        units_.append({"v": v.tolist(), "unit": voices._unit(v).tolist(), "unit_dot": intros._unit(v).tolist(),
                       "unit64": intros._unit(v.astype(float)).tolist()})
    u["units"] = units_
    lsap = []
    for _ in range(60):
        r, c = int(rng.integers(1, 7)), int(rng.integers(1, 7))
        m = rng.integers(0, 4, (r, c)).astype(float) if rng.random() < 0.5 else rng.standard_normal((r, c))
        from scipy.optimize import linear_sum_assignment
        rows, cols = linear_sum_assignment(m)
        lsap.append({"cost": m.tolist(), "rows": rows.tolist(), "cols": cols.tolist()})
    u["lsap"] = lsap
    ss = []
    for _ in range(40):
        arr = np.sort(rng.integers(0, 30, int(rng.integers(0, 25))) / 4.0)
        if rng.random() < 0.3:
            rng.shuffle(arr)
        keys = (rng.integers(-2, 34, 2) / 4.0).tolist()
        ss.append({"arr": arr.tolist(), "keys": keys, "out": np.searchsorted(arr, keys).tolist()})
    u["searchsorted"] = ss
    vals = np.concatenate([rng.standard_normal(300).astype(f32), (rng.standard_normal(100) * 1e-5).astype(f32),
                           np.array([65504, 65520, 70000, 6e-8, 3e-8, 2.98e-8, 0.0, -0.0, 1e-9], f32)])
    u["half"] = [[f(v), int(np.array([v], np.float16).view(np.uint16)[0])] for v in vals]
    u["half64"] = [[float(v), int(np.array([v], np.float16).view(np.uint16)[0])] for v in rng.standard_normal(100)]
    names = ["Jordan Lee", "  jordan   LEE ", "Zoë O'Brien-Smith", "!!!", "", "İlker Ünal", "Dr. A. B. Carter"]
    u["key_of"] = [[n, voices.key_of(n)] for n in names]
    words = ["Irvie", "Ervey", "Tim", "Tymm", "Ashcraft", "Robert", "Rupert", "Lloyd", "Pfister", "Jackson", "Yvonne",
             "Halyna", "Holina", "a", "", "O'Neil"]
    u["soundex"] = [[w, intros.soundex(w)] for w in words]
    import difflib
    pairs = [("holina", "halyna"), ("tim", "timothy"), ("irvie", "ervey"), ("abcd", "bcda"), ("", ""), ("a", ""),
             ("cindy", "sandy"), ("mariah", "maria"), ("abxcdyab", "abycdxab")]
    long_a = "".join(rng.choice(list("abcde "), 260))
    long_b = "".join(rng.choice(list("abcde "), 240))
    pairs.append((long_a, long_b))
    u["ratio"] = [[a, b, difflib.SequenceMatcher(None, a, b).ratio()] for a, b in pairs]
    staff = ["Ervey Castillo", "Tim Barlow", "Tim Allen", "Jordan Lee", "Halyna Moroz", "Cindy Walsh"]
    heard = ["Irvie Castillo", "Tim", "Jordan", "Jordon", "Halina", "Sindy", "Max", "Ervey Castilo"]
    u["staff_spelling"] = {"staff": staff, "cases": [[h, intros.staff_spelling({"name": h}, staff)] for h in heard]}
    # introductions and short bits on a made-up conversation
    script = [(0, "Hi everyone, I'm Jordan Lee and I run the program."), (1, "Thanks."),
              (1, "My name is Sam, I teach math. Say like, I'm Joe Schmo, right?"), (0, "Yeah."),
              (1, "I'm going to start. I'm Not sure."), (2, "So"), (1, "we begin with fractions today and"),
              (0, "Okay, yeah"), (1, "then decimals. Name's Pat-Smith Jones here."), (2, "Mm-hmm."),
              (1, "Right, and that's it for me. I am Éric. éI'm Tim."), (0, "Great."), (0, "Next item is the budget.")]
    ws, t = [], 0.0
    for spk, text in script:
        for w in text.split():
            ws.append({"t": round(t, 2), "end": round(t + 0.3, 2), "w": w, "spk": spk})
            t += 0.4
        t += 1.2 if spk != 2 else 4.0
    import engine
    turns = engine.turns(ws)
    u["conversation"] = {
        "words": ws, "turns": turns, "turn_words": engine.turn_words(ws),
        "tidy_moves": tidy.tidy_moves(ws, turns, engine.turn_words(ws)), "layout": tidy.layout(turns),
        "find": intros.find(ws), "segments": __import__("speakers").segments_of(ws),
        "replies": [[w["w"], tidy.plain(w["w"]), tidy.is_reply([w["w"]])] for w in ws]}
    data = {"title": "", "seconds": t + 3725.6, "names": {"1": "Sam Teacher"}, "turns": turns, "words": ws}
    import tempfile
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp) / "2026-12-05_101500_Made-up"
        folder.mkdir()
        (folder / "transcript.json").write_text(json.dumps(data, indent=1), encoding="utf-8")
        engine.render(folder)
        u["render"] = {"folder": folder.name, "data": data, "md": (folder / "transcript.md").read_text(encoding="utf-8")}
    for name, args in [("reassign_spk", (3, 5, 2, None)), ("reassign_new", (0, 2, None, "Robin New")),
                       ("reassign_same", (6, 9, None, " sam teacher "))]:
        d = json.loads(json.dumps(data))
        spk = engine.reassign(d, *args)
        u[name] = {"args": list(args), "spk": spk, "json": json.dumps(d, indent=1)}
    u["with_guesses"] = {"names": {"0": "Typed"}, "guesses": {"0": ["X", 0.7], "2": ["Y", 0.81]},
                         "out": engine.with_guesses({"0": "Typed"}, {0: ("X", 0.7), 2: ("Y", 0.81)})}
    # a tiny library and meeting: recognize, LiveNames, learn
    u["library"] = tiny_library(rng, engine)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(u), encoding="utf-8")
    print(f"wrote {out} ({out.stat().st_size // 1024} KB)")


def tiny_library(rng, engine):
    import tempfile
    f32 = np.float32
    base = rng.standard_normal((3, 192)).astype(f32)  # three made-up voices
    with tempfile.TemporaryDirectory() as tmp:
        lib, folder = Path(tmp) / "voices", Path(tmp) / "2026-12-05_110000"
        folder.mkdir()
        files = {}
        for k, name in enumerate(["Ann Example", "Bo Example"]):
            person = lib / voices.key_of(name)
            person.mkdir(parents=True)
            (person / "person.json").write_text(json.dumps({"name": name}))
            for m in range(3 - k):
                c = voices._unit(base[k] + rng.standard_normal(192).astype(f32) * 0.6)
                s = {"version": 1, "name": name, "meeting": f"old-{m}", "model": voices.MODEL, "seconds": 30.0 + m,
                     "center": np.round(c, 5).tolist()}
                (person / f"old-{m}.json").write_text(json.dumps(s))
        (lib / "other").mkdir()
        (lib / "other" / "x.json").write_text(json.dumps({"model": "ecapa", "center": [1.0], "name": "Other"}))
        for p in lib.rglob("*.json"):
            files[str(p.relative_to(lib))] = p.read_text()
        # a meeting: three speakers, each 8 runs of 0.6-4 s
        words, spans, prints, t = [], [], [], 0.0
        for run in range(24):
            spk = run % 3
            d = float(rng.choice([0.6, 1.2, 2.0, 2.0, 3.5]))
            spans.append([t, t + d])
            prints.append(base[spk] + rng.standard_normal(192).astype(f32) * 0.5)
            for q in range(int(d / 0.4) + 1):
                words.append({"t": round(t + q * 0.4, 2), "end": round(t + q * 0.4 + 0.3, 2), "w": f"w{run}", "spk": spk})
            t += d + 0.5
        voices.save_prints(folder, np.array(prints, f32), np.array(spans, f32))
        npz = (folder / voices.PRINTS_FILE).read_bytes()
        data = {"title": "Made up", "names": {"0": "Ann Example", "1": "Cy New", "2": "Bo Example"},
                "guessed": {"2": 0.7}, "words": words}
        pr, sp = voices.load_prints(folder)
        found = voices.voices_in(words, pr, sp)
        people = voices.people(lib)
        rec = voices.recognize(found, lib=lib, least=1.0)
        live = voices.LiveNames(lib)
        livenames = [live.name(pr[i], float(sp[i, 1] - sp[i, 0])) for i in range(len(sp))]
        voices.datetime = FixedTime
        voices.np = StableArgsort()
        try:
            learned = voices.learn(folder, data, lib=lib, computer=COMPUTER)
        finally:
            voices.datetime, voices.np = datetime, np
        after = {str(p.relative_to(lib)): p.read_text() for p in lib.rglob("*.json")}
        return {
            "files": files, "npz": list(npz), "meeting": folder.name, "data": data,
            "unit_prints_first": pr[0].tolist(), "spans": sp.tolist(),
            "owner": voices.runs_by_speaker(words, sp).tolist(),
            "voices": {str(s): {"center": v[0].tolist(), "seconds": v[1], "idx": v[2].tolist()} for s, v in found.items()},
            "people": [[k, p["name"], p["seconds"], len(p["samples"])] for k, p in people.items()],
            "scores": {str(s): [voices.person_score(v[0], p) for p in people.values()] for s, v in found.items()},
            "recognize": {str(s): list(v) for s, v in rec.items()},
            "live": livenames, "learned": learned, "after": after,
        }


# ---------------------------------------------------------------- real meetings (copies)

def copy_meeting(src, dest):
    dest.mkdir(parents=True, exist_ok=True)
    for name in MEETING_FILES:
        if (src / name).exists():
            shutil.copy2(src / name, dest / name)


def prepare(work, library, meetings):
    if work.exists():
        shutil.rmtree(work)
    src = work / "src"
    shutil.copytree(library, src / "voices")
    for m in meetings:
        copy_meeting(m, src / "meetings" / m.name)
    for side in ("py", "dart"):
        for kind in ("plain", "suggest", "learn", "tidy", "npz"):
            for m in meetings:
                copy_meeting(src / "meetings" / m.name, work / side / kind / m.name)
        for m in meetings:
            # tidy starts from the transcript as it was before tidying (or as it is, marked untidied)
            folder = work / side / "tidy" / m.name
            before = folder / "transcript-before-tidy.json"
            data = json.loads((before if before.exists() else folder / "transcript.json").read_text(encoding="utf-8"))
            data.pop("tidied", None)
            (folder / "transcript.json").write_text(json.dumps(data, indent=1), encoding="utf-8")
            if before.exists():
                before.unlink()
        shutil.copytree(src / "voices", work / side / "voices_learn")
    shutil.copytree(src / "voices", work / "py" / "voices_learn_stable")


def pure(folder, lib):
    """Results of the steps that change nothing, for one meeting."""
    data = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    words = data.get("words") or []
    out = {}
    import engine
    out["layout"] = tidy.layout(data.get("turns", []))
    out["tidy_moves"] = [list(m) for m in tidy.tidy_moves(words, engine.turns(words), engine.turn_words(words))]
    before = folder / "transcript-before-tidy.json"
    if before.exists():
        bw = json.loads(before.read_text(encoding="utf-8")).get("words") or []
        out["tidy_moves_before"] = [list(m) for m in tidy.tidy_moves(bw, engine.turns(bw), engine.turn_words(bw))]
    out["find"] = intros.find(words)
    loaded = voices.load_prints(folder)
    if loaded is None:
        return out
    prints, spans = loaded
    out["n_prints"] = len(spans)
    out["owner"] = voices.runs_by_speaker(words, spans).tolist()
    found = voices.voices_in(words, prints, spans)
    out["voices"] = {str(s): {"center": v[0].tolist(), "seconds": v[1], "idx": v[2].tolist()} for s, v in found.items()}
    people = voices.people(lib)
    out["people"] = list(people)
    out["scores"] = {str(s): [voices.person_score(v[0], p) for p in people.values()] for s, v in found.items()}
    guessed = data.get("guessed", {})
    typed = {s: n for s, n in data.get("names", {}).items() if s not in guessed}
    unnamed = {s: v for s, v in found.items() if str(s) not in typed}
    rec = voices.recognize(unnamed, skip_names=typed.values(), lib=lib)
    out["recognize"] = {str(s): list(v) for s, v in rec.items()}
    out["recognize_all"] = {str(s): list(v) for s, v in voices.recognize(found, lib=lib).items()}
    names, g = engine.with_guesses(typed, rec)
    out["with_guesses"] = [names, g]
    staff = voices.staff_names(lib)
    named = {int(k) for k in typed}
    sug = intros.suggest(words, prints, spans, found, named, people.values(), staff)
    out["intros"] = {str(s): list(v) for s, v in sug.items()}
    sug0 = intros.suggest(words, prints, spans, found, set(), people.values(), staff)
    out["intros_unnamed"] = {str(s): list(v) for s, v in sug0.items()}
    live = voices.LiveNames(lib)
    secs = spans[:, 1] - spans[:, 0]
    out["live"] = [live.name(prints[i], float(secs[i])) for i in range(len(spans))]
    out["live_raw"] = live_scores(live, prints[: min(len(prints), 200)])
    # reassign: three made-up edits on a copy
    edits = []
    if len(words) > 50:
        spk0 = words[0]["spk"]
        existing = next((n for s, n in data.get("names", {}).items() if n), None)
        for args in [(5, 7, spk0, None), (30, 31, None, "Conformance Person"), (40, 45, None, existing)]:
            if args[2] is None and not args[3]:
                continue
            d = json.loads(json.dumps(data))
            spk = engine.reassign(d, *args)
            edits.append({"args": list(args), "spk": spk, "json": json.dumps(d, indent=1)})
    out["reassign"] = edits
    return out


def live_scores(live, prints):
    """Every person's live score for each print (float32, as LiveNames.name computes it)."""
    out = []
    for x in prints:
        x = voices._unit(x)
        out.append([float(np.sort(c @ x)[::-1][:2].mean()) for _, c in live.people])
    return out


def run_python(work, meetings):
    import engine
    lib = work / "src" / "voices"
    golden = {"meetings": [m.name for m in meetings], "now": NOW.isoformat(), "computer": COMPUTER, "results": {}}
    for m in meetings:
        print(f"python: {m.name}", flush=True)
        res = pure(work / "src" / "meetings" / m.name, lib)
        os.environ["MEETING_VOICES"] = str(lib)
        plain = work / "py" / "plain" / m.name
        engine.render(plain)
        res["render_md"] = (plain / "transcript.md").read_text(encoding="utf-8")
        with contextlib.redirect_stdout(io.StringIO()):
            res["introduce"] = engine.introduce(plain)
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                engine.suggest(work / "py" / "suggest" / m.name)
            res["suggest_line"] = out.getvalue().strip()
            res["tidied"] = engine.tidy_meeting(work / "py" / "tidy" / m.name)
        golden["results"][m.name] = res
    # learn every meeting in turn into a copy of the library: numpy as it is, and with stable ties
    voices.datetime = FixedTime
    try:
        for libname, npmod in (("voices_learn", np), ("voices_learn_stable", StableArgsort())):
            voices.np = npmod
            for m in meetings:
                folder = work / "py" / "learn" / m.name
                data = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
                learned = voices.learn(folder, data, lib=work / "py" / libname, computer=COMPUTER)
                golden["results"][m.name]["learned_" + libname] = learned
    finally:
        voices.datetime, voices.np = datetime, np
    (work / "golden.json").write_text(json.dumps(golden), encoding="utf-8")
    print(f"wrote {work / 'golden.json'}")


def check_npz(work):
    """numpy reads the voiceprints.npz files Dart wrote (DIR/dart/npz) back to the same arrays."""
    ok = bad = 0
    for folder in sorted((work / "dart" / "npz").iterdir()):
        src = work / "src" / "meetings" / folder.name / voices.PRINTS_FILE
        if not src.exists():
            continue
        want = np.load(src)
        got = np.load(folder / voices.PRINTS_FILE)
        same = (got["prints"].dtype == np.float16 and np.array_equal(got["prints"], want["prints"])
                and got["spans"].dtype == np.float32 and np.array_equal(got["spans"], want["spans"])
                and str(got["model"]) == voices.MODEL and voices.load_prints(folder) is not None)
        ok, bad = ok + same, bad + (not same)
        print(f"{folder.name}: {'same arrays' if same else 'DIFFERENT'}")
    print(f"npz written by Dart, read by numpy: {ok} same, {bad} different")
    return bad == 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--units", type=Path)
    ap.add_argument("--work", type=Path)
    ap.add_argument("--voices", type=Path, default=voices.library_dir())
    ap.add_argument("--meeting", type=Path, action="append", default=[])
    ap.add_argument("--check-npz", type=Path)
    a = ap.parse_args()
    if a.units:
        units(a.units)
    if a.work:
        meetings = [m.resolve() for m in a.meeting]
        prepare(a.work, a.voices, meetings)
        run_python(a.work, meetings)
    if a.check_npz:
        sys.exit(0 if check_npz(a.check_npz) else 1)


if __name__ == "__main__":
    main()
