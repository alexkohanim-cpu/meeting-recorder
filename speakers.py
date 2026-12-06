"""Who said what: voice-print short runs of words, group the prints, give every word a speaker.

Settings were chosen on real meetings plus public recordings with known speakers (2 to 15+).
"""
import numpy as np
import sherpa_onnx
from scipy.cluster.hierarchy import fcluster, linkage

RATE = 16000
THRESHOLD = 0.8     # automatic count: voices further apart than this (cosine) stay separate
MIN_LONG = 1.0      # seconds; only runs at least this long are used to find the voices
MIN_SHARE = 0.005   # a group with less of the speech than this is noise, not a person
FORCED_SHARE = 0.02  # the same bar when the number of people was given
MOST = 15
PRESENCE = 1.0      # how much a voice's nearby speech counts when a short bit is unclear (0 = off)
WIDTH = 300.0       # seconds; what "nearby" means (1.0 / 300 s: bench 0.907 -> 0.921, nothing worse)


def units(words, gap=0.4, longest=8.0):
    """Runs of word indexes with no real pause or sentence end; usually one speaker each."""
    out, cur = [], [0]
    for i in range(1, len(words)):
        prev = words[i - 1]
        if (words[i]["t"] - prev["end"] > gap or prev["w"].endswith((".", "?", "!"))
                or words[i]["t"] - words[cur[0]]["t"] > longest):
            out.append(cur)
            cur = []
        cur.append(i)
    out.append(cur)
    return out


def embed(audio, words, model, progress):
    """One unit-length voice print and (start, end) per run of words."""
    ex = sherpa_onnx.SpeakerEmbeddingExtractor(
        sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=str(model), num_threads=6))
    runs = units(words)
    prints, spans = [], []
    for n, run in enumerate(runs):
        if n % 20 == 0:
            progress("Telling speakers apart", n / len(runs))
        a, b = words[run[0]]["t"] - 0.1, words[run[-1]]["end"] + 0.2
        piece = audio[max(int(a * RATE), 0):int(b * RATE)]
        if len(piece) < RATE // 2:  # pad very short runs from their surroundings
            mid = int((a + b) / 2 * RATE)
            piece = audio[max(mid - RATE // 4, 0):mid + RATE // 4]
        stream = ex.create_stream()
        stream.accept_waveform(RATE, piece[:RATE * 19])
        stream.input_finished()
        v = np.array(ex.compute(stream))
        prints.append(v / (np.linalg.norm(v) + 1e-9))
        spans.append((a, b))
    return np.array(prints), np.array(spans)


def centers(x, lab, weight, ids):
    c = np.stack([(x[lab == i] * weight[lab == i, None]).sum(0) for i in ids])
    return c / (np.linalg.norm(c, axis=1, keepdims=True) + 1e-9)


def group(x, spans, people=0):
    """Return each run's similarity to every voice found: array (runs, voices)."""
    seconds = spans[:, 1] - spans[:, 0]
    use = seconds >= MIN_LONG
    if use.sum() < 2:
        use = np.ones(len(x), bool)
    if len(x) < 2 or people == 1:
        return np.ones((len(x), 1))
    xl, weight = x[use], seconds[use]
    tree = linkage(xl, method="average", metric="cosine")

    def big(lab, share):
        """Groups holding enough speech to be a person, largest first."""
        total = {i: weight[lab == i].sum() / weight.sum() for i in np.unique(lab)}
        order = sorted(total, key=total.get, reverse=True)
        return [i for i in order if total[i] >= share] or order[:1]

    lab = fcluster(tree, THRESHOLD, criterion="distance")
    good = big(lab, MIN_SHARE)
    if people and len(good) < people:  # cut finer until enough groups are big enough to be people
        for n in range(people, min(4 * people + 10, len(xl)) + 1):
            finer = fcluster(tree, n, criterion="maxclust")
            found = big(finer, FORCED_SHARE)
            if len(found) > len(good):  # never end up with fewer voices than the automatic count
                lab, good = finer, found
            if len(good) >= people:
                break
    good = good[:people or MOST]  # more voices than people: keep the ones who talk most
    good = np.array(good)
    keep = np.isin(lab, good)
    c = centers(xl[keep], lab[keep], weight[keep], good)
    lab = good[(xl @ c.T).argmax(1)]
    for _ in range(3):  # let every run move to the nearest voice
        ids = np.unique(lab)
        lab = ids[(xl @ centers(xl, lab, weight, ids).T).argmax(1)]
    return x @ centers(xl, lab, weight, np.unique(lab)).T


def per_word(words, spans, sim):
    """Blend the runs covering each word, then let each sentence agree on one speaker."""
    t = np.array([(w["t"] + w["end"]) / 2 for w in words])
    score = np.zeros((len(words), sim.shape[1]))
    mid = spans.mean(1)
    soft = np.exp(10 * sim)
    soft /= soft.sum(1, keepdims=True)
    for u, (a, b) in enumerate(spans):
        lo, hi = np.searchsorted(t, [a, b])
        if hi > lo:
            near = np.maximum(1 - np.abs(t[lo:hi] - mid[u]) / ((b - a) / 2 + 0.3), 0.1)
            score[lo:hi] += soft[u] * near[:, None]
    for i in np.flatnonzero(score.sum(1) == 0):
        score[i] = soft[np.abs(mid - t[i]).argmin()]
    if PRESENCE:
        score = score / (score.sum(1, keepdims=True) + 1e-9) * presence(spans, sim, t) ** PRESENCE
    for run in units(words, gap=0.7, longest=30):
        score[run] = score[run].sum(0)
    return smooth(words, score.argmax(1))


def presence(spans, sim, t):
    """For each time in t, each voice's share of the clear speech (runs of 1.5 s or more) around it.
    Someone who was in the room for two minutes should not collect a stray "yeah" half an hour away."""
    secs = spans[:, 1] - spans[:, 0]
    who = sim.argmax(1)
    mid = spans.mean(1)
    near = np.zeros((len(t), sim.shape[1]))
    for c in range(sim.shape[1]):
        m = (secs >= 1.5) & (who == c)
        if m.any():
            d = (t[:, None] - mid[None, m]) / WIDTH
            near[:, c] = (np.exp(-0.5 * d * d) * secs[None, m]).sum(1)
    near += 1.0  # about a second of speech each: nobody is ruled out completely
    return near / near.sum(1, keepdims=True)


def smooth(words, who):
    """A word or two flipping to another voice inside someone's sentence is noise."""
    cuts = [0, *(np.flatnonzero(np.diff(who)) + 1), len(who)]
    for a, b in zip(cuts[1:-2], cuts[2:-1]):
        if (b - a <= 2 and who[a - 1] == who[b] and words[b - 1]["end"] - words[a]["t"] < 1.5
                and not words[a - 1]["w"].endswith((".", "?", "!"))
                and words[a]["t"] - words[a - 1]["end"] < 1.5 and words[b]["t"] - words[b - 1]["end"] < 1.5):
            who[a:b] = who[b]
    return who


def segments_of(words):
    out = []
    for w in words:
        if out and out[-1][2] == w["spk"] and w["t"] - out[-1][1] < 0.6:
            out[-1][1] = w["end"]
        else:
            out.append([w["t"], w["end"], w["spk"]])
    return out


def assign(audio, words, model, people=0, progress=lambda *a: None):
    """Set w["spk"] on every word and return [start, end, speaker] segments."""
    return assign_with_prints(audio, words, model, people, progress)[0]


def assign_with_prints(audio, words, model, people=0, progress=lambda *a: None):
    """As assign(), and also return the voice prints and their (start, end) times."""
    if not words:
        return [], np.zeros((0, 192), np.float32), np.zeros((0, 2), np.float32)
    x, spans = embed(audio, words, model, progress)
    if people == 1:
        found = np.zeros(len(words), int)
    else:
        found = per_word(words, spans, group(x, spans, people))
    number = {s: i for i, s in enumerate(dict.fromkeys(found.tolist()))}  # in order of appearance
    for w, s in zip(words, found.tolist()):
        w["spk"] = number[s]
    return segments_of(words), x, spans
