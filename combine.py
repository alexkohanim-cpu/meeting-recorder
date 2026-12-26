"""Two recordings of one meeting (for example the laptop at one end of the table and a phone at the
other), combined after the meeting into one transcript.

1. align()      finds where the second recording sits on the first one's clock, and how fast its
                clock runs, from the loudness pattern of both (no shared clock is needed).
2. warp()       puts the second recording on the first one's timeline.
3. fuse_stretches() takes the words of each stretch of speech from the recording that heard it
                better: the one the speech model is surer of, helped by loudness and word count.
                (frame_choice() and fuse_words(), the loudness-only rule it replaced, stay for comparison.)
5. seat_prints() voice prints from both recordings plus where the voice sits between them (how much
                louder it is on one than the other): people with similar voices in different seats
                come apart.

engine.combine() runs the whole thing on a meeting folder.

Measured: AMI meetings with true speakers and human transcripts, two
devices simulated as the room array plus the close mics of the two people sitting near each device;
and a real meeting (a phone at one end of the table, a laptop headset recording at the other;
reference = names checked by hand on the phone's transcript, which favours the phone).
                          word error rate            words with the right speaker
                          IS1009a    ES2004a         IS1009a   ES2004a   real
  first device alone       23.9%      24.2%           88.5%     94.4%    98.2%
  second device alone      25.2%      20.7%           90.2%     65.8%    93.6%
  combined (this file)     21.6%      22.5%           93.3%     96.1%    97.0%
Combined always beat the first recording alone. Words chosen by fuse_stretches (2026-12-10; the
rule was tuned on IS1009a and ES2004a, then checked on three meetings it had not seen):
  word error rate     A alone   B alone   loudness (fuse_words)   fuse_stretches
  IS1009a              22.8%     26.4%          21.8%                 21.1%
  ES2004a              24.2%     20.9%          22.6%                 18.5%
  ES2004b (unseen)     17.5%     17.4%          18.7%                 16.0%
  IS1009b (unseen)     16.7%     16.4%          16.0%                 14.9%
  TS3003a (unseen)     20.5%     26.4%          18.9%                 18.1%
On two speakerphones in a real room it also took "90 seconds" where the louder one heard "10".
Grouping by both voice prints without the seat
collapsed to 67% on ES2004a (one poor device spoils it); the seat prevents that. Tighter word
choice (DECIDE 0-2 dB) helped one meeting and hurt the other; 3 dB is the best compromise.
Alignment on the real meeting matched the hand alignment to 0.02 s.
"""
import numpy as np

RATE = 16000
HOP = 160           # 10 ms loudness frames for alignment
DECIDE = 3.0        # dB: frame_choice's loudness rule (the words are chosen by fuse_stretches)
GAP = 0.3           # s of silence in both readings that ends a stretch of speech
LEVEL_WEIGHT = 0.03  # mean log-probability per dB the second recording is louder than usual
COUNT_WEIGHT = 0.05  # per word one reading heard more than the other
NO_WORDS = -9.0     # the mean log-probability of a reading that heard nothing in a stretch
SEAT_WEIGHT = 0.25  # seat vs the two voice prints (each 1); best on AMI IS1009a + ES2004a and kept the real meeting at 7 voices
SEAT_RANGE = 15.0   # dB of level difference that maps to opposite ends of the table
MIN_CONFIDENCE = 0.3  # loudness patterns must line up at least this well (the real meeting: 0.76)
MODE = "seat"       # "a" (first device's voices), "both" (both devices' voices), "seat" (both + seat)
SEAT_LOOSER = 1.0   # 1.1 fixed over-splitting in the AMI simulation but merged real people in the real meeting


def envelope(x, hop=HOP):
    n = len(x) // hop
    e = np.log((x[:n * hop].reshape(n, hop) ** 2).mean(1) + 1e-8)
    return (e - e.mean()) / (e.std() + 1e-9)


def _xcorr_lag(a, b):
    """Lag L (frames) maximising sum a[t] * b[t + L], over every overlap, via FFT."""
    n = len(a) + len(b)
    size = 1 << (n - 1).bit_length()
    c = np.fft.irfft(np.fft.rfft(b, size) * np.conj(np.fft.rfft(a, size)), size)
    lags = np.concatenate([np.arange(0, len(b)), np.arange(-len(a) + 1, 0)])
    vals = np.concatenate([c[:len(b)], c[size - len(a) + 1:]])
    overlap = np.minimum(len(a), np.minimum(len(b), np.minimum(len(b) - lags, len(a) + lags))).clip(1)
    score = vals / overlap * (overlap > 30 * 100)  # at least 30 s of overlap
    i = int(score.argmax())
    return int(lags[i]), float(score[i])


def align(a, b, windows=6, window_s=180):
    """(offset_s, rate, confidence): b's time = offset_s + a's time * rate, for the shared part.

    The coarse lag comes from the whole recordings; the clock rate from the lag measured in several
    windows spread over the overlap (phones and laptops drift a little: 0.14 s per hour in the real meeting)."""
    ea, eb = envelope(a), envelope(b)
    lag, conf = _xcorr_lag(ea, eb)
    t0, t1 = max(0, -lag), min(len(ea), len(eb) - lag)  # a-frames that b also covers
    pts = []
    w = window_s * 100
    if t1 - t0 > 2 * w:
        for c in np.linspace(t0 + w / 2, t1 - w / 2, windows):
            s = int(c - w / 2)
            seg = ea[s:s + w]
            lo, hi = max(0, s + lag - 300), min(len(eb), s + lag + w + 300)
            best = max(((float(np.dot(seg, eb[k:k + w])) / w, k - s) for k in range(lo, hi - w)),
                       default=None)
            if best and best[0] > 0.3:
                pts.append((c, best[1]))
    if len(pts) >= 3:
        # The least-squares line, as a closed form with the sums in order (not np.polyfit, which goes
        # through LAPACK): the Flutter app's combine.dart does the same arithmetic, so both put the
        # second recording at the very same place (a last-bit difference changed 6 words in the real meeting).
        n = len(pts)
        mc = ml = 0.0
        for c, l in pts:
            mc += float(c)
            ml += l
        mc, ml = mc / n, ml / n
        sxy = sxx = 0.0
        for c, l in pts:
            sxy += (float(c) - mc) * (l - ml)
            sxx += (float(c) - mc) * (float(c) - mc)
        slope = sxy / sxx
        inter = ml - slope * mc
        return inter / 100.0, 1.0 + slope, conf
    return lag / 100.0, 1.0, conf


def warp(b, offset_s, rate, n):
    """b on a's timeline: sample i of the result is b at time offset + i/RATE * rate. Silence where
    b did not record."""
    src = offset_s * RATE + np.arange(n) * rate
    out = np.interp(src, np.arange(len(b)), b, left=0.0, right=0.0).astype(np.float32)
    return out


def level_db(x, spans):
    out = np.zeros(len(spans))
    for k, (s, e) in enumerate(spans):
        seg = x[int(s * RATE):int(e * RATE)]
        out[k] = 10 * np.log10(float((seg ** 2).mean()) + 1e-10) if len(seg) else -100.0
    return out


def frame_choice(a, b2, frame=0.2, smooth=1.0):
    """Per 0.2 s frame: True where the second recording is louder by DECIDE dB, smoothed over ~1 s
    so a single loud bang does not flip it. Level gaps are measured against the median gap, so a
    phone that simply records louder overall is not preferred everywhere."""
    hop = int(frame * RATE)
    n = min(len(a), len(b2)) // hop
    la = 10 * np.log10((a[:n * hop].reshape(n, hop) ** 2).mean(1) + 1e-10)
    lb = 10 * np.log10((b2[:n * hop].reshape(n, hop) ** 2).mean(1) + 1e-10)
    speech = np.maximum(la, lb) > np.percentile(np.maximum(la, lb), 40)
    d = lb - la
    d = d - np.median(d[speech]) if speech.any() else d
    k = max(1, int(smooth / frame))
    d = np.convolve(d, np.ones(k) / k, mode="same")
    return d > DECIDE, frame


def fuse_words(words_a, words_b, choice, frame):
    """Words of a, except where the second recording is clearly better: there, its words."""
    def pick(w):
        i = int((w["t"] + w["end"]) / 2 / frame)
        return 0 <= i < len(choice) and bool(choice[i])
    out = [dict(w, src="a") for w in words_a if not pick(w)]
    out += [dict(w, src="b") for w in words_b if pick(w)]
    out.sort(key=lambda w: w["t"])
    return out


def stretches(words_a, words_b, gap=GAP):
    """Stretches of speech: [start, end] of runs of words from either reading with no silence of
    more than gap seconds between them."""
    out = []
    for t, end in sorted((w["t"], w["end"]) for w in words_a + words_b):
        if out and t - out[-1][1] <= gap:
            out[-1][1] = max(out[-1][1], end)
        else:
            out.append([t, end])
    return out


def _mean(xs):
    total = 0.0
    for x in xs:
        total += x
    return total / len(xs)


def _median(xs):
    s = sorted(xs)
    n = len(s)
    return s[n // 2] if n % 2 else (s[n // 2 - 1] + s[n // 2]) / 2


def corrections(saved, first):
    """The words of saved that somebody corrected by hand (the Flutter app's Correct words): at the same
    time as in first, the transcript kept before the first correction, but with another text."""
    heard = {w["t"]: w["w"] for w in first}
    return [w for w in saved if w["t"] in heard and heard[w["t"]] != w["w"]]


def keep_corrections(words, corrected):
    """A new reading with the corrected words in place of what was heard there, marked "kept"."""
    def replaced(w):
        middle = (w["t"] + w["end"]) / 2
        return any(w["t"] == c["t"] or c["t"] <= middle < c["end"] for c in corrected)
    return sorted([w for w in words if not replaced(w)]
                  + [{"t": c["t"], "end": c["end"], "w": c["w"], "lp": 0.0, "kept": True} for c in corrected],
                  key=lambda w: w["t"])


def fuse_stretches(words_a, words_b, a, b2):
    """For each stretch of speech, all the words of the reading that heard it better: the one the
    speech model is surer of (mean log-probability of its words, "lp"), helped a little by being
    louder than usual and by having heard more words. Loudness alone (fuse_words) kept the louder
    device's wrong words ("10 seconds" where the other device heard "90 seconds"); a device that
    dropped words tends to be sure of the few it kept, hence the word count. A stretch with a word
    corrected by hand ("kept") stays as it is in words_a."""
    spans = stretches(words_a, words_b)
    if not spans:
        return []
    gaps = [float(y - x) for x, y in zip(level_db(a, spans), level_db(b2, spans))]
    usual = _median(gaps)
    out, i, j = [], 0, 0
    for (s, e), gap in zip(spans, gaps):
        xa, xb = [], []
        while i < len(words_a) and words_a[i]["t"] <= e:
            xa.append(words_a[i]); i += 1
        while j < len(words_b) and words_b[j]["t"] <= e:
            xb.append(words_b[j]); j += 1
        ma = _mean([w["lp"] for w in xa]) if xa else NO_WORDS
        mb = _mean([w["lp"] for w in xb]) if xb else NO_WORDS
        score = (mb - ma) + LEVEL_WEIGHT * (gap - usual) + COUNT_WEIGHT * (len(xb) - len(xa))
        out += [dict(w, src="b") for w in xb] if score > 0 and not any(w.get("kept") for w in xa) else [dict(w, src="a") for w in xa]
    return out


def seat_prints(pa, pb, la, lb):
    """One vector per stretch: both voice prints and the seat, so that cosine similarity is
    (voice on a + voice on b + SEAT_WEIGHT * seat agreement) / (2 + SEAT_WEIGHT)."""
    d = (la - lb)
    d = d - np.median(d)
    theta = np.clip(d / SEAT_RANGE, -1, 1) * (np.pi / 2)
    unit = lambda v: v / (np.linalg.norm(v, axis=1, keepdims=True) + 1e-9)
    s = np.sqrt(SEAT_WEIGHT)
    x = np.hstack([unit(pa), unit(pb), s * np.cos(theta)[:, None], s * np.sin(theta)[:, None]])
    return unit(x)


def features(pa, pb, la, lb, mode=None):
    """(vectors to group, grouping threshold) for the chosen MODE. Mixing in the seat makes every
    pair of stretches look more alike, so the threshold shrinks with it."""
    import speakers
    mode = mode or MODE
    unit = lambda v: v / (np.linalg.norm(v, axis=1, keepdims=True) + 1e-9)
    if mode == "a":
        return pa, speakers.THRESHOLD
    if mode == "both":
        return unit(np.hstack([unit(pa), unit(pb)])), speakers.THRESHOLD
    return seat_prints(pa, pb, la, lb), speakers.THRESHOLD * 2 / (2 + SEAT_WEIGHT) * SEAT_LOOSER
