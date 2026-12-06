"""Names from introductions: "Hi, I'm Sam, I'm with ..." suggests who a speaker is.

The speaker label an introduction lands on is not trusted by itself: in big meetings one label can
hold several people, or a pile of short bits from many (in one real
meeting, one label held five people's introductions). Instead the stretch of speech where someone introduces
themselves is used as a sample of their voice, and compared with every speaker's voice:

- a speaker gets the name only when one introduction clearly matches it (score >= MATCH and MARGIN
  ahead of the next speaker), and no introduction with another name matches it too;
- speakers with a typed name or a name from the voice library keep it;
- a misheard first name ("Holina") becomes the library's full name ("Halyna Moroz") only when the
  introduction's voice also matches that person;
- otherwise the names list (voices.staff_names(), imported by the user) fixes the spelling when exactly
  one colleague fits ("Irvie Castillo" -> "Ervey Castillo"; two Tims stay "Tim"), unless the voice
  library knows that colleague and the voice is clearly someone else (a different Cindy).

Checked on the author's own meetings: every introduction on an already-named speaker agreed with the
name (6 of 6), and in a two-device meeting the speaker introduced by a name was the one loudest on
that person's own microphone. A made-up example ("say like, I'm Joe Schmo") is skipped.
Suggestions show with "?" like voice-library ones; only names typed or confirmed are learned.
"""
import bisect
import difflib
import re

import numpy as np

MATCH = 0.50
MARGIN = 0.10
LEAST_SPEECH = 15.0  # seconds; a speaker needs this much speech to be named
ANCHOR_MAX = 6.0  # seconds of speech after "I'm ..." used as the voice sample

NAME = r"([A-Z][a-z]+(?:[-'][A-Z][a-z]+)?)"
PATTERN = re.compile(r"\b(?:I'm|I am|[Mm]y name is|[Nn]ame's|[Mm]y name's)\s+" + NAME + r"(?:\s+" + NAME + r")?")
# Words that follow "I'm" with a capital letter without being a name
NOT_NAMES = {
    "Going", "Not", "Just", "So", "Sure", "Fine", "Glad", "Happy", "Excited", "Back", "Done", "Ready", "Sorry",
    "Good", "Here", "Okay", "Gonna", "Like", "The", "A", "An", "In", "On", "At", "With", "From", "Still", "Also",
    "Really", "Very", "Thinking", "Trying", "Looking", "Working", "Saying", "Talking", "Doing", "Getting", "Kind",
    "Pretty", "Actually", "Literally", "Basically", "Totally", "Always", "Never", "Only", "All", "Over", "Out",
    "Up", "Down", "Gone", "Old", "New", "Curious", "Interested", "Confused", "Worried", "Assuming", "Guessing",
    "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday", "Yes", "No", "Yeah", "Well",
    "Oh", "Um", "Uh", "Hi", "Hello", "Hey", "And", "But", "Or", "If", "It", "That", "This", "There", "What",
    "Part", "One", "Two", "Three", "Responsible", "Retired", "Teaching", "Leaving", "Coming", "Moving", "Mr",
    "Mrs", "Ms", "Dr", "Director", "Principal", "Teacher", "Instructor", "Assistant", "Manager", "Ok", "Right",
}
NOT_SURNAMES = NOT_NAMES | {"I", "And", "From", "With", "Here", "The"}
# "say like, I'm Joe Schmo": an example, not an introduction (looked for in the same sentence only)
QUOTING = {"say", "says", "saying", "like", "example", "imagine", "pretend", "goes"}


def _unit(v):
    return v / (np.linalg.norm(v) + 1e-9)


def find(words):
    """[{name, first, start, end, index, quote}] for each "I'm <Name>" in the words."""
    text, starts, pos = [], [], 0
    for w in words:
        starts.append(pos)
        text.append(w["w"])
        pos += len(w["w"]) + 1
    text = " ".join(text)
    out = []
    for m in PATTERN.finditer(text):
        first, last = m.group(1), m.group(2)
        if first in NOT_NAMES:
            continue
        if last in NOT_SURNAMES:
            last = None
        i = bisect.bisect_right(starts, m.start()) - 1
        before = []
        for w in reversed(words[max(0, i - 4):i]):
            if w["w"].endswith((".", "?", "!")):
                break
            before.append(w["w"].lower().strip(",;:"))
        if any(b in QUOTING for b in before):
            continue
        j = i
        while j + 1 < len(words) and words[j + 1]["t"] - words[i]["t"] < ANCHOR_MAX and \
                (j < i + 2 or not words[j]["w"].endswith((".", "?", "!"))):
            j += 1
        quote_end = min(len(words), j + 1)
        out.append({"name": first + (" " + last if last else ""), "first": first, "start": words[i]["t"],
                    "end": words[j]["end"], "index": i,
                    "quote": " ".join(w["w"] for w in words[i:quote_end])})
    return out


def suggest(words, prints, spans, voices_found, named, library_people=(), staff=()):
    """{speaker: (name, score, quote, start)} for unnamed speakers that introduced themselves.

    voices_found: {speaker: (center, seconds, ...)}; named: speakers that already have a name;
    library_people: voices.people().values(), for full names of misheard first names;
    staff: colleagues' full names (voices.staff_names()), for spelling."""
    if prints is None or not len(prints):
        return {}
    votes = {}  # speaker -> [(name, score, quote, start)]
    for intro in find(words):
        overlap = np.clip(np.minimum(spans[:, 1], intro["end"]) - np.maximum(spans[:, 0], intro["start"]), 0, None)
        if overlap.sum() < 0.5:
            continue
        sample = _unit((prints * overlap[:, None]).sum(0))
        scored = sorted(((float(sample @ _unit(v[0])), s) for s, v in voices_found.items() if v[1] >= LEAST_SPEECH),
                        reverse=True)
        if not scored:
            continue
        best, spk = scored[0]
        runner_up = scored[1][0] if len(scored) > 1 else -1.0
        if best < MATCH or best - runner_up < MARGIN:
            continue
        votes.setdefault(spk, []).append((full_name(intro, sample, library_people, staff), round(best, 3),
                                          intro["quote"], round(intro["start"], 2)))
    out = {}
    for spk, vs in votes.items():
        if spk in named or len({v[0].split()[0].lower() for v in vs}) > 1:
            continue  # named already, or several people's introductions land on this speaker
        out[spk] = max(vs, key=lambda v: (len(v[0]), v[1]))  # the fullest form of the name
    return out


def soundex(word):
    """A sound-alike key; a leading vowel counts as any vowel, so Irvie and Ervey share A610."""
    word = re.sub(r"[^a-z]", "", word.lower())
    if not word:
        return ""
    codes = {**dict.fromkeys("bfpv", "1"), **dict.fromkeys("cgjkqsxz", "2"), **dict.fromkeys("dt", "3"),
             "l": "4", **dict.fromkeys("mn", "5"), "r": "6"}
    out, last = ["A" if word[0] in "aeiouy" else word[0].upper()], codes.get(word[0], "")
    for ch in word[1:]:
        code = codes.get(ch, "")
        if code and code != last:
            out.append(code)
        if ch not in "hw":
            last = code
    return ("".join(out) + "000")[:4]


def _alike(said, known):
    said, known = said.lower(), known.lower()
    return said == known or (soundex(said) == soundex(known)
                             and difflib.SequenceMatcher(None, said, known).ratio() >= 0.5
                             and abs(len(said) - len(known)) <= 2)


def _voice_score(sample, person):
    centers = [_unit(np.asarray(s["center"], float)) for s in person["samples"]]
    return float(np.mean(sorted((float(sample @ c) for c in centers), reverse=True)[:2]))


def staff_spelling(intro, staff):
    """The one colleague whose name fits what was heard, or None.

    Said with a surname: that surname and a sound-alike first name ("Irvie Castillo" -> "Ervey
    Castillo"). First name only: an exact first name, else a sound-alike one, and only when exactly
    one colleague fits (two Tims stay "Tim")."""
    said = intro["name"].split()
    if len(said) >= 2:
        fits = [n for n in staff if n.split()[-1].lower() == said[-1].lower() and _alike(said[0], n.split()[0])]
    else:
        fits = [n for n in staff if n.split()[0].lower() == said[0].lower()]
        if not fits:
            fits = [n for n in staff if _alike(said[0], n.split()[0])]
    return fits[0] if len(fits) == 1 else None


def full_name(intro, sample, library_people, staff=(), close=0.75, voice=0.45, veto=0.30):
    """The name to suggest: the library's when the first name sounds alike and the voice agrees; else
    the staff list's spelling unless the voice library knows that colleague and the voice is clearly
    not theirs; else the name as heard."""
    first = intro["first"].lower()
    library_people = list(library_people)
    for p in library_people:
        lib_first = p["name"].split()[0].lower()
        if difflib.SequenceMatcher(None, first, lib_first).ratio() >= close and _voice_score(sample, p) >= voice:
            return p["name"]
    spelled = staff_spelling(intro, staff) if staff else None
    if spelled:
        known = next((p for p in library_people if p["name"].lower() == spelled.lower()), None)
        if known is None or _voice_score(sample, known) >= veto:
            return spelled
    return intro["name"]
