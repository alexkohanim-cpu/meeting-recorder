"""The second look at who said what (flutter_app/lib/engine/again.dart) in plain numpy, to check the Dart against.

    python tests/again_golden.py      (rewrite flutter_app/test/fixtures/again.json, from made-up voices)

The settings were chosen with this file on real meetings. The Python app does not use it: see flutter_app/PARITY.md.
A change of a rule or a number in again.dart belongs here first. One entry per stretch (a run of words from
speakers.units):

    x      voice print, unit length           mark   "?", "." or "": how its last word ends
    talk   seconds spoken + 0.3               pause  seconds of quiet until the next stretch
    voice  the voice it has now               mid    its middle, in seconds
"""
import json
from pathlib import Path

import numpy as np

CLEAR_TALK, CLEAR_GAP = 1.2, 0.15
SPLIT, SPLIT_LEAST, SPLIT_OWN = 0.65, 20.0, 0.55
JOIN, JOIN_LEAST, JOIN_LARGER = 0.70, 10.0, 0.85
SMALL, TINY, ALIKE_LEAST = 90.0, 10.0, 0.25
WEIGHT, WEIGHT_PER_SECOND = 30.0, 10.0
NEARBY, FLOOR = 300.0, 10.0
SURE, KEPT = 0.9, 0.65
WORTH, MOST_QUESTIONS = 3.0, 20


def unit(v): return v / (np.linalg.norm(v, axis=-1, keepdims=True) + 1e-9)
def centre(x, w): return unit((x * w[:, None]).sum(0))


def own(x, w):
    """How alike the stretches of one voice are: each against the centre of the others, on average."""
    if len(x) < 2:
        return 0.0
    t = (x * w[:, None]).sum(0)
    return float(np.mean([unit(t - x[i] * w[i]) @ x[i] for i in range(len(x))]))


def pairs_alike(x, w):
    """How alike the stretches of one voice are two by two, on average: does not depend on how many there are."""
    if len(x) < 2:
        return 0.0
    t = (x * w[:, None]).sum(0)
    q = float((w * w).sum())
    return (float(t @ t) - q) / (float(w.sum()) ** 2 - q)


def halves(x, w, rounds=20):
    """Two-means, started along the direction in which the prints differ most (power iteration)."""
    mean = (x * w[:, None]).sum(0) / w.sum()
    d = x - mean
    way = unit(d[int(((d * d).sum(1) * w).argmax())])
    for _ in range(100):
        way = unit(((d @ way) * w) @ d)
    lab = (d @ way > 0).astype(int)
    for _ in range(rounds):
        if lab.min() == lab.max():
            break
        new = (x @ np.stack([centre(x[lab == j], w[lab == j]) for j in (0, 1)]).T).argmax(1)
        if (new == lab).all():
            break
        lab = new
    return lab


def solid(voice, talk, s):
    """The stretches that say what voice s sounds like: long enough, or all when there are not two of them."""
    k = (voice == s) & (talk >= CLEAR_TALK)
    return k if k.sum() >= 2 else voice == s


def of(x, talk, voice, s):
    k = solid(voice, talk, s)
    return centre(x[k], talk[k])


def split(x, talk, voice):
    """One voice that is really two people becomes two voices: [(voice, new voice)]."""
    todo, made, new = [int(s) for s in np.unique(voice)], [], int(voice.max()) + 1
    while todo:
        s = todo.pop()
        k = np.flatnonzero((voice == s) & (talk >= CLEAR_TALK))
        if len(k) < 6 or talk[k].sum() < 2 * SPLIT_LEAST:
            continue
        lab = halves(x[k], talk[k])
        w = [talk[k][lab == j].sum() for j in (0, 1)]
        if min(w) < SPLIT_LEAST or min((lab == 0).sum(), (lab == 1).sum()) < 3:
            continue
        c = np.stack([centre(x[k][lab == j], talk[k][lab == j]) for j in (0, 1)])
        if c[0] @ c[1] >= SPLIT or min(own(x[k][lab == j], talk[k][lab == j]) for j in (0, 1)) < SPLIT_OWN:
            continue
        mine = np.flatnonzero(voice == s)
        voice[mine[(x[mine] @ c.T).argmax(1) == int(np.argmin(w))]] = new
        made.append((s, new))
        todo += [s, new]
        new += 1
    return made


def join(x, talk, voice, names, typed):
    """Two voices that sound the same are one person, unless they have different names: [(gone, into)]."""
    out = []

    def risky(alike, a, b):  # a name typed on a small voice takes a larger one without asking only from JOIN_LARGER
        small, large = sorted((a, b), key=lambda s: float(talk[voice == s].sum()))
        return small in typed and large not in names and alike < JOIN_LARGER
    while True:
        vs = [int(s) for s in np.unique(voice)]
        c = {s: of(x, talk, voice, s) for s in vs}
        sec = {s: talk[solid(voice, talk, s)].sum() for s in vs}
        pairs = [(float(c[a] @ c[b]), a, b) for i, a in enumerate(vs) for b in vs[i + 1:]
                 if not (a in names and b in names and names[a] != names[b])
                 and not risky(float(c[a] @ c[b]), a, b) and min(sec[a], sec[b]) >= JOIN_LEAST]
        best = max(pairs, default=(0, 0, 0))
        if best[0] < JOIN:
            return out
        _, a, b = best
        if a not in typed and (b in typed or talk[voice == b].sum() > talk[voice == a].sum()):
            a, b = b, a
        voice[voice == b] = a
        out.append((b, a))
        if a not in names and b in names:
            names[a] = names[b]  # the name goes with the person


def dissolve(x, talk, voice, typed):
    """A small voice nobody named, whose stretches are not alike or are nearer to someone else: scraps. [voice]"""
    gone = []
    while len(np.unique(voice)) > 1:
        vs = [int(s) for s in np.unique(voice)]
        c = {s: of(x, talk, voice, s) for s in vs}
        worst = None
        for s in vs:
            k = solid(voice, talk, s)
            sec = float(talk[k].sum())
            if s in typed or sec > SMALL:
                continue
            alike = pairs_alike(x[k], talk[k])
            gap = own(x[k], talk[k]) - max(float(c[s] @ c[h]) for h in vs if h != s)
            if (alike < ALIKE_LEAST or gap < -0.05 or (sec < TINY and gap < 0.10)) and (worst is None or alike < worst[0]):
                worst = (alike, s)
        if worst is None:
            return gone
        s = worst[1]
        rest = [h for h in vs if h != s]
        k = voice == s
        voice[k] = np.array(rest)[(x[k] @ np.stack([c[h] for h in rest]).T).argmax(1)]
        gone.append(s)
    return gone


def change(mark, pause):
    """How often the speaker changes after a stretch, counted on seven recordings."""
    if mark == "?":
        return .20 if pause < .3 else .40
    if mark == ".":
        return .13 if pause < .3 else .17
    return .015 if pause < .3 else .035 if pause < .8 else .115 if pause < 1.6 else .18 if pause < 3 else .25


def decide(x, talk, voice, mark, pause, mid, fixed=()):
    """Every stretch again, among the voices in the room, with the stretches before and after it: (voices, chances)."""
    vs = np.unique(voice)
    voice = voice.copy()
    if len(vs) == 1:
        return vs, np.ones((len(x), 1))
    for _ in range(3):
        c = np.stack([of(x, talk, voice, s) for s in vs])
        sim = x @ c.T
        top = np.sort(sim, 1)
        clear = (top[:, -1] - top[:, -2] >= CLEAR_GAP) & (talk >= CLEAR_TALK)
        lab = sim.argmax(1)
        c = np.stack([centre(x[clear & (lab == j)], talk[clear & (lab == j)])
                      if (clear & (lab == j)).sum() >= 3 else c[j] for j in range(len(vs))])
        sim = x @ c.T
        voice = np.where(clear, vs[sim.argmax(1)], voice)
    n, k = sim.shape
    seen = np.exp((WEIGHT + WEIGHT_PER_SECOND * np.minimum(talk, 4))[:, None] * (sim - sim.max(1, keepdims=True))) + 1e-6
    lab = sim.argmax(1)
    for i, s in dict(fixed).items():
        seen[i] = 1e-12
        seen[i, list(vs).index(s)] = 1
        lab[i] = list(vs).index(s)
    near = np.stack([(np.exp(-.5 * ((mid[:, None] - mid[None, lab == j]) / NEARBY) ** 2) * talk[None, lab == j]).sum(1)
                     for j in range(k)], 1) + FLOOR
    go = np.zeros((n, k, k))  # the chance to go from voice a to voice b after stretch i
    for i in range(n - 1):
        p = change(mark[i], pause[i])
        w = np.tile(np.sqrt(near[i + 1]), (k, 1))
        np.fill_diagonal(w, 0)
        go[i] = p * w / w.sum(1, keepdims=True) + (1 - p) * np.eye(k)
    f, b = np.zeros((n, k)), np.ones((n, k))
    f[0] = seen[0] * near[0]
    f[0] /= f[0].sum()
    for i in range(1, n):
        f[i] = seen[i] * (f[i - 1] @ go[i - 1])
        f[i] /= f[i].sum()
    for i in range(n - 2, -1, -1):
        b[i] = go[i] @ (seen[i + 1] * b[i + 1])
        b[i] /= b[i].sum()
    p = f * b
    return vs, p / p.sum(1, keepdims=True)


def look_again(x, talk, voice, mark, pause, mid, names=None, typed=None, fixed=()):
    """Who said each stretch, how sure, and what happened to the voices.
    names: {voice: name}, typed or certain; typed: the voices named by hand; fixed: {stretch: voice} moved by hand."""
    names = dict(names or {})
    typed = set(names) if typed is None else set(typed)
    voice = np.array(voice).copy()
    made = split(x, talk, voice)
    joined = join(x, talk, voice, names, typed)
    before = voice.copy()
    gone = dissolve(x, talk, voice, typed)
    vs, p = decide(x, talk, voice, mark, pause, mid, fixed)
    best, sure = vs[p.argmax(1)], p.max(1)
    return (np.where((sure >= SURE) | np.isin(before, gone), best, before), sure, best,
            dict(split=made, joined=joined, gone=gone), p, vs)


def doubt(x, talk, voice, best, sure, vs):
    """The chance that a stretch has the wrong voice after the second look."""
    vs = np.array(sorted(set(int(v) for v in vs) | set(int(v) for v in voice)))
    c = np.stack([of(x, talk, voice, s) if (voice == s).any() else np.zeros(x.shape[1]) for s in vs])
    sim = x @ c.T
    i, j = np.arange(len(x)), np.searchsorted(vs, voice)
    others = sim.copy()
    others[i, j] = -9
    gap = np.clip(sim[i, j] - others.max(1), -.3, .4) if len(vs) > 1 else np.full(len(x), .4)
    unsure = np.clip(np.log10(1 - np.minimum(sure, 1) + 1e-6), -6, 0)
    return np.where(voice != best, KEPT, 1 / (1 + np.exp(-(0.56 + 0.76 * unsure - 1.68 * gap))))


def questions(chance, words):
    """The stretches to ask about, most wrong words first; none that brings fewer than WORTH words."""
    gain = chance * words
    return [int(i) for i in np.argsort(-gain, kind="stable") if gain[i] >= WORTH][:MOST_QUESTIONS]


# ---------------------------------------------------------------- made-up voices

def people(k, dim, like=.45, seed=1):
    """k made-up people whose voices are about `like` alike."""
    r = np.random.default_rng(seed)
    base = unit(r.normal(size=dim))
    return unit(np.sqrt(like) * base + np.sqrt(1 - like) * unit(r.normal(size=(k, dim))))


def talk_of(who, secs, c, noise, seed):
    """A print per stretch: the person's voice plus noise, more of it in short stretches."""
    r = np.random.default_rng(seed)
    s = noise * np.sqrt(np.minimum(2.0 / np.maximum(secs, .3), 4))[:, None] * unit(r.normal(size=(len(who), c.shape[1])))
    return unit(c[who] + s)


def cases():
    r = np.random.default_rng(11)
    c = people(4, dim=24, seed=3)
    n = 90
    who = np.where(r.random(n) < .55, 0, r.integers(1, 4, n))
    secs = np.where(who == 0, r.uniform(1.5, 7, n), r.uniform(.4, 4.5, n))
    talk = np.round(secs + .3, 3)
    x = np.round(talk_of(who, secs, c, noise=.6, seed=4), 4)
    mid = np.round(np.cumsum(secs + .6), 3)
    mark = [str(m) for m in r.choice([".", "?", ""], n, p=[.6, .2, .2])]
    pause = np.round(r.choice([.1, .5, 1.0, 2.0, 4.0], n), 3)
    words = np.maximum(1, np.round(secs * 2.6)).astype(int)
    scraps = np.where((secs < 1.9) & (r.random(n) < .5), 8, who)
    twice = np.where((who == 0) & (np.arange(n) % 2 == 0), 9, who)
    short = np.where((secs < 1.8) & (who > 0) & (r.random(n) < .7), 0, who)
    both = {0: "Jordan Lee", 9: "Sam Park"}
    out = []
    for title, voice, names, typed, fixed in (
            ("short answers given to the leader", short, {}, [], {}),
            ("two people in one voice", np.where(who == 3, 2, who), {}, [], {}),
            ("one person in two voices", twice, {}, [], {}),
            ("the same with two typed names", twice, both, [0, 9], {}),
            ("the same with a certain and a typed name", twice, both, [9], {}),
            ("a voice of scraps", scraps, {}, [], {}),
            ("a passage moved by hand stays", who, {}, [], {int(np.flatnonzero(who == 0)[4]): 2})):
        new, sure, best, did, _, vs = look_again(x, talk, voice, mark, pause, mid, names, typed, fixed)
        wrong = doubt(x, talk, new, best, sure, vs)
        out.append(dict(
            name=title, voice=voice.tolist(), names={str(k): v for k, v in names.items()}, typed=typed,
            fixed={str(k): v for k, v in fixed.items()},
            expected=dict(voice=new.tolist(), sure=np.round(sure, 6).tolist(), split=did["split"], joined=did["joined"],
                          gone=did["gone"], wrong=np.round(wrong, 6).tolist(), questions=questions(wrong, words))))
        print("%-42s right before %.2f, after %.2f %s" % (title, np.mean(voice == who), np.mean(new == who), did))
    return dict(prints=x.tolist(), talk=talk.tolist(), mark=mark, pause=pause.tolist(), mid=mid.tolist(),
                words=words.tolist(), cases=out)


if __name__ == "__main__":
    out = Path(__file__).resolve().parent.parent / "flutter_app" / "test" / "fixtures" / "again.json"
    out.write_text(json.dumps(cases(), separators=(",", ":")), encoding="utf-8")
