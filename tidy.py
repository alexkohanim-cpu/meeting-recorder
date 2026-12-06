"""Short bits: the one- and two-word scraps ("so", "but", "yeah") that land on the wrong speaker.

Voice prints of a fraction of a second are unreliable, so the speaker step often hands such scraps to
another voice, or collects them into a "Speaker N" made of nothing else. Two remedies:

tidy_moves()  gives a scrap of at most 2 words back to the person talking on both sides of it, when
              it sits within 3 s of their talk. Measured on 18 AMI/ICSI meetings with the true
              speaker of every word: of the words it moves, 123
              become right and 37 become wrong (77% of changes right). Variants that were worse:
              3+ words (more broken than fixed at 4), and giving a scrap between two different
              people to the one before (lost accuracy).

layout()      decides how the transcript reads: a short reply ("Yeah.", "Okay.") from someone else
              that is left over is shown inside the passage it answers, not as a passage of its own.
              It changes nothing in the data, so who said it stays as the speaker step decided.
"""

MOST_WORDS = 2
GAP = 3.0  # seconds of quiet allowed on each side of a scrap

REPLIES = {"yeah", "yes", "yep", "yup", "yea", "okay", "ok", "right", "mhm", "mm-hmm", "uh-huh", "hmm", "sure", "no",
           "nope", "exactly", "true", "cool", "alright", "oh", "uh", "um", "mm", "wow", "great", "good", "nice",
           "absolutely", "correct", "gotcha", "perfect", "yes.", "thanks", "totally"}


def plain(word):
    return word.lower().strip(".,?!;:\"'…-")


def is_reply(words):
    """True for a stock reply such as "Yeah." or "Okay, yeah"."""
    return bool(words) and all(plain(w) in REPLIES for w in words)


def tidy_moves(words, turns, ranges):
    """[(first word, last word, speaker)] scraps to give back to the person talking around them.
    turns and ranges come from engine.turns(words) and engine.turn_words(words)."""
    out = []
    for k in range(1, len(turns) - 1):
        cur, before, after = turns[k], turns[k - 1], turns[k + 1]
        a, b = ranges[k]
        if b - a + 1 > MOST_WORDS or cur["spk"] == before["spk"] or after["spk"] != before["spk"]:
            continue
        if cur["start"] - before["end"] > GAP or after["start"] - cur["end"] > GAP:
            continue
        if b > a and is_reply([w["w"] for w in words[a:b + 1]]):
            continue  # "Okay, yeah" is more often a real answer
        out.append((a, b, before["spk"]))
    return out


def layout(turns):
    """For reading, one of "new", "aside" or "continue" per turn.

    aside:    a short reply from someone else, shown at the end of the passage it answers.
    continue: the same person carrying on after such a reply, shown in the same paragraph."""
    out = []
    main = None  # the turn the current paragraph belongs to
    for k, t in enumerate(turns):
        prev = turns[k - 1] if k else None
        how = "new"
        if prev is not None and main is not None:
            near = t["start"] - prev["end"] <= GAP
            n = len(t["text"].split())
            if (near and n <= MOST_WORDS and t["spk"] != turns[main]["spk"]
                    and is_reply(t["text"].split())):
                how = "aside"
            elif near and out[-1] == "aside" and t["spk"] == turns[main]["spk"]:
                how = "continue"
        if how == "new":
            main = k
        out.append(how)
    return out
