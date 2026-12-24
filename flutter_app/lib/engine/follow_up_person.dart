part of 'meeting_notes.dart';

// Who has to do a follow-up. The summary, the lists, the filters, the counts and copied text all ask
// here, and get the names the voices have now: a line keeps the names of the day it was written, and
// people name a voice, or correct a wrong name, days later.

/// How names are compared: capitals, double spaces and the ’ a phone types do not make someone else of a person.
String nameKey(String name) => name.trim().toLowerCase().replaceAll('’', "'").replaceAll(_whiteSpace, ' ');

/// [names] with each person once.
List<String> distinctNames(Iterable<String> names) {
  final seen = {''};
  return [
    for (final name in names)
      if (seen.add(nameKey(name))) name.trim().replaceAll(_whiteSpace, ' '),
  ];
}

/// The person who has a follow-up, or who said it.
class FollowUpPerson {
  const FollowUpPerson(this.name, {this.voice, this.guess = false, this.everyone = const {}});

  /// "Sam Park", or "Speaker 3" for a voice without a name, as the transcript calls it.
  final String name;

  /// The voice to name to settle who this is. Null when the name is sure.
  final int? voice;

  /// The app only suggests [name] for that voice.
  final bool guess;

  /// Every name in the meeting, as [nameKey] has it, and whether it is sure.
  final Map<String, bool> everyone;

  /// False for "Speaker 3".
  bool get named => voice == null || guess;

  /// "Sam Park", "Sam Park?" for a suggested name, "Speaker 3".
  String get label => guess ? '$name?' : name;

  /// Whether this is [other]. A first name alone is enough only when nobody else in the meeting has it.
  bool isSame(String? other) {
    if (other == null || !named) return false;
    final mine = nameKey(name), theirs = nameKey(other);
    if (mine == theirs) return mine.isNotEmpty;
    final (short, long) = mine.length < theirs.length ? (mine, theirs) : (theirs, mine);
    if (short.isEmpty || short.contains(' ') || !long.startsWith('$short ')) return false;
    final here = everyone.keys.where((name) => name.split(' ').first == short).toList();
    return here.isEmpty || here.length == 1 && {mine, theirs}.contains(here.single);
  }

  /// Whether this is surely [you], the person using this device.
  bool isYou(String? you) => !guess && isSame(you);

  /// Whether this can still turn out to be [you]: a voice without a name, unless another one is yours.
  bool mayBeYou(String? you) =>
      !named && !everyone.entries.any((other) => other.value && FollowUpPerson(other.key, everyone: everyone).isSame(you));

  /// What the screen calls them. Copied and shared text takes [label]: its reader is someone else.
  String shown(String? you) => isYou(you) ? 'You' : label;
}

/// Whom a few words of a quote are for: "I'll", "we need to", "can you" or "Riley will". For someone
/// else than the speaker, when these are only quoted or left to do it: "Pat wrote back, I'll", "I'll ask
/// Riley to". Else for nobody.
enum _For { me, us, you, them, nobody }

/// [said] from "I'll" on, [words] without it.
typedef _Ask = ({int quote, _For whom, String? name, bool again, String said, String words, Set<String> about});

/// Tells who has the follow-ups of one meeting. Make one for a meeting and ask it about every line.
class FollowUpPeople {
  FollowUpPeople(this.meeting);
  final Meeting meeting;

  late final _talk = _Talk(meeting, const []);

  /// See [FollowUpPerson.everyone].
  late final Map<String, bool> _everyone = () {
    final names = <String, bool>{};
    for (final MapEntry(key: voice, value: name) in meeting.names.entries) {
      if (nameKey(name) case final key when key.isNotEmpty) names[key] = _sure(voice) || (names[key] ?? false);
    }
    return names;
  }();

  bool _sure(String voice) => !meeting.guessed.containsKey(voice) || meeting.automatic.contains(voice);

  /// The voices in the order the transcript numbers them; none when it is damaged.
  late final List<int> _voices = () {
    try {
      return meeting.speakerOrder;
    } catch (_) {
      return const <int>[];
    }
  }();

  /// Who has to do [line]; null when nobody can tell.
  FollowUpPerson? whoHas(MeetingNoteExcerpt line) {
    final owner = line.owner?.trim();
    if (owner == null) return _fromWords(line).who;
    if (owner.isEmpty) return null; // someone took the name off
    // The app itself puts the speaker's name on "I'll send it". Also kept or edited, that line belongs
    // to the voice, whatever it is called now.
    final own = owner == line.speaker?.trim() && (!line.touched || _forSelf.hasMatch(line.sourceText));
    // A language model names a voice without a name as the transcript does: "Speaker 3".
    final asIs = line.touched || _speakerNumber.hasMatch(nameKey(owner));
    if (line.touched && !own) return _corrected(line, owner) ?? _typed(owner);
    final (:who, :whom, :ask) = _fromWords(line);
    // Whoever quotes somebody, or only asks for it, does not have it. After "can you send it?" the app does
    // not name the speaker: on a line someone changed, that name was typed in an earlier version.
    if (own && (whom == _For.them || whom == _For.you && !line.touched)) return who;
    final voice = own ? _voice(_voiceOf(line)) : null;
    // A clear promise comes before the name a language model picked.
    if (whom == _For.me && who != null && who.label != voice?.label && _clear(line, ask!)) return who;
    return voice ?? (asIs ? _typed(owner) : _called(owner)) ?? who;
  }

  /// Who said [line], to show for one that nobody has. Null when it was typed, or nobody can tell any more.
  FollowUpPerson? saidBy(MeetingNoteExcerpt line) =>
      line.hasSource ? _voice(_voiceOf(line)) : _called(line.speaker);

  /// [line] once someone keeps it, still with whom it showed. A name on it counts as typed from then on:
  /// one that comes from a promise is left out, and the line goes on following that voice.
  MeetingNoteExcerpt kept(MeetingNoteExcerpt line) {
    if (line.touched || line.owner == null) return line.copyWith(approved: true);
    final who = whoHas(line)?.label, said = _fromWords(line);
    final promised = said.whom == _For.me && said.who?.label == who;
    final speaker = (promised || line.owner == line.speaker) && saidBy(line)?.label == who;
    // The first of these with which the line still shows the same person.
    final number = _speakerNumber.hasMatch(nameKey(line.owner!));
    for (final owner in [if (speaker) line.speaker, if (promised) null, if (number) line.owner, who]) {
      final kept = line.copyWith(approved: true, owner: owner);
      if (whoHas(kept)?.label == who) return kept;
    }
    return give(line.copyWith(approved: true, owner: null), who);
  }

  /// [line] as it comes back from the edit window, and kept. The name goes on last: with other words the
  /// line can sound like someone else's, and the window showed whose it is.
  MeetingNoteExcerpt edited(MeetingNoteExcerpt line, ({String text, String? owner, DateTime? due}) to) =>
      give(kept(line).copyWith(editedText: to.text == line.text ? null : to.text, due: to.due), to.owner);

  /// [line] with [owner] put on it by hand. Blank takes the person off, also when the words name one; who
  /// has it already, as the screen says it, changes nothing: that line still follows the voice.
  MeetingNoteExcerpt give(MeetingNoteExcerpt line, String? owner) {
    final name = owner?.trim() ?? '';
    if (name == (whoHas(line)?.label ?? '')) return line;
    final given = line.copyWith(
      owner: name.isEmpty ? null : name,
      // Next to the same speaker it would pass for the app's own. The passage still tells who said it.
      speaker: line.hasSource ? null : line.speaker,
    );
    return name.isEmpty && whoHas(given) != null ? given.copyWith(owner: '') : given;
  }

  FollowUpPerson? _voice(int? spk) {
    if (spk == null) return null;
    final key = '$spk', name = (meeting.names[key] ?? '').trim().replaceAll(_whiteSpace, ' ');
    if (name.isEmpty) {
      return _voices.contains(spk) ? FollowUpPerson(meeting.nameOf(spk), voice: spk, everyone: _everyone) : null;
    }
    final guess = !_sure(key);
    return FollowUpPerson(name, voice: guess ? spk : null, guess: guess, everyone: _everyone);
  }

  /// Whoever the meeting calls [name] now: a sure name before one that is only suggested, and for
  /// "Sam Park?" the other way round.
  FollowUpPerson? _called(String? name) {
    final guess = _guessed.hasMatch(name ?? ''), key = nameKey((name ?? '').replaceFirst(_guessed, ''));
    if (key.isEmpty) return null;
    final found = [
      for (final MapEntry(key: voice, value: other) in meeting.names.entries)
        if (nameKey(other) == key) ?_voice(int.tryParse(voice)),
    ];
    return found.where((who) => who.guess == guess).firstOrNull ?? found.firstOrNull;
  }

  /// Riley, whose surname was corrected after "Riley, can you send it?" was kept. A name someone typed is
  /// not looked at: [give] leaves no speaker next to it.
  FollowUpPerson? _corrected(MeetingNoteExcerpt line, String owner) {
    if (line.speaker == null || _called(owner) != null) return null;
    final said = _fromWords(line), first = nameKey(owner).split(' ').first;
    return said.whom == _For.you && nameKey(said.who?.name ?? '').split(' ').first == first ? said.who : null;
  }

  /// A name someone typed or picked counts as it is. "Speaker 3" is the voice with that number, and
  /// "Sam Park?" was a suggestion when the line was saved.
  FollowUpPerson _typed(String name) {
    if (_guessed.hasMatch(name)) {
      if (_called(name) case final who?) return who;
    }
    final key = nameKey(name);
    final number = int.tryParse(_speakerNumber.firstMatch(key)?[1] ?? '');
    if (number != null && number > 0 && number <= _voices.length) return _voice(_voices[number - 1])!;
    final spelled = meeting.names.values.where((other) => nameKey(other) == key).firstOrNull ?? name;
    return FollowUpPerson(spelled.trim().replaceAll(_whiteSpace, ' '), everyone: _everyone);
  }

  /// From what was said: "I'll send it" is for the voice saying it, "Riley, can you send it?" for Riley,
  /// and "we need to send it" for nobody in particular. [whom] says which of these it is, [ask] in what words.
  ({FollowUpPerson? who, _For whom, _Ask? ask}) _fromWords(MeetingNoteExcerpt line) {
    if (!line.hasSource) return (who: null, whom: _For.nobody, ask: null);
    final quotes = line.sourceText.split('\n'), verb = _verb(line); // a language model can cite several people
    final asks = [for (final (i, quote) in quotes.indexed) ..._asks(i, quote, verb)];
    final real = [for (final ask in asks) if (ask.whom != _For.nobody) ask];
    // "I'm out on Friday, can you send the budget?" holds two: take the one this line is about.
    _Ask? closest(String text) {
      final about = _aboutWords(text);
      final whole = real.any((ask) => ask.about.isNotEmpty && about.containsAll(ask.about));
      _Ask? best;
      var most = -9;
      for (final ask in whole ? real : asks) {
        final shared = ask.about.intersection(about).length;
        if (shared == 0) continue;
        // A promise wins a draw. Words for nobody have to hold clearly more of the line.
        final score = shared * 4 + switch (ask.whom) { _For.me => 1, _For.nobody => -5, _ => 0 };
        if (score > most) (best, most) = (ask, score);
      }
      return best;
    }

    // Reworded until no word is left: still about what it was about, or about the one promise there is.
    final best = closest('${line.summary ?? ''} ${line.text}') ??
        closest(line.summary ?? line.sourceText) ??
        (quotes.length == 1 && real.every((ask) => ask.whom == _For.me) ? real.firstOrNull : null);
    if (best?.whom == _For.me) return (who: _voice(_voiceOf(line, best)), whom: _For.me, ask: best);
    if (best?.name case final name?) return (who: _called(name), whom: _For.you, ask: best);
    // "Can you print the map?", then "Sure, I'll do that." or "I'll print the map tonight." from someone
    // else. "We need to print it" can also be answered by whoever said it.
    var asking = best?.whom == _For.you || best?.whom == _For.them ? _voiceOf(line, best) : null;
    final about = _aboutWords('${line.summary ?? ''} ${line.text}');
    bool answers(_Ask ask) {
      final shared = ask.about.intersection(about).length;
      return ask.whom == _For.me && shared > 1 && shared * 2 > ask.about.length && _promises(ask.words, verb);
    }

    for (final ask in best == null ? asks : asks.skip(asks.indexOf(best) + 1)) {
      if (!ask.again && !answers(ask)) continue;
      if (ask.name case final name?) return (who: _called(name), whom: _For.you, ask: ask);
      final voice = _voiceOf(line, ask);
      if (ask.whom == _For.you) asking = voice;
      if (ask.whom == _For.me && voice != asking) return (who: _voice(voice), whom: _For.me, ask: ask);
    }
    return (who: null, whom: best?.whom ?? _For.nobody, ask: best);
  }

  /// What [line] says to do, "print" for "Print the map". Empty when it begins with somebody's name.
  String _verb(MeetingNoteExcerpt line) {
    final first = _plainWords(line.summary ?? line.text).firstOrNull ?? '';
    return _talk.words.contains(first) ? '' : first;
  }

  /// Whether the speaker of [ask] promises just what [line] says, in the same word or with "I'll do that".
  bool _clear(MeetingNoteExcerpt line, _Ask ask) {
    final verb = _verb(line);
    return ask.again && _doThat.hasMatch(ask.words) || _promises(ask.words, verb) && !_theirs(verb).hasMatch(ask.words);
  }

  /// Every promise and request in a quote, up to where its sentence ends, and the words in between.
  /// [verb] is what the line they are for says to do: "print".
  List<_Ask> _asks(int quote, String said, String verb) {
    final text = said.replaceAll('’', "'").replaceAll(_noises, ''); // a phone types ’
    // Not all of a lecture without a pause: with every "I'll" in it that would add up.
    String before(RegExpMatch lead) => text.substring(math.max(0, lead.start - 400), lead.start).trimRight();
    int after(RegExpMatch lead) => _fillers.matchAsPrefix(text, lead.end)?.end ?? lead.end;
    final leads = <RegExpMatch>[], quoted = <RegExpMatch>{};
    for (final lead in _talk.leads.allMatches(text)) {
      final ahead = before(lead), mine = lead.namedGroup('i') != null;
      if (!(mine && _ownWords.hasMatch(ahead))) {
        if (mine && _quoted.hasMatch(ahead)) {
          quoted.add(lead);
        } else if (_notNow.hasMatch(ahead)) {
          continue;
        }
      }
      // "I can send it" is an offer, "I can see why" is not.
      if (_mayPromise.hasMatch(lead[0]!) && _talk.ask.matchAsPrefix(text, lead.start) == null) continue;
      // "I'll make sure to send it" is one promise, "could you please send it" one request.
      if (leads.isNotEmpty && _urging.hasMatch(lead[0]!) && lead.start <= after(leads.last)) continue;
      leads.add(lead);
    }
    final asks = <_Ask>[];
    void add(_For whom, String words, {String? name, String said = ''}) => asks.add((
      quote: quote,
      whom: whom,
      name: name,
      again: whom != _For.nobody && whom != _For.them && _sameThing.hasMatch(words),
      said: said,
      words: words,
      about: _aboutWords(words),
    ));
    var at = 0;
    for (final (i, lead) in leads.indexed) {
      add(_For.nobody, text.substring(at, lead.start));
      final next = i + 1 < leads.length ? leads[i + 1].start : text.length;
      final from = math.min(after(lead), next), stop = text.substring(from, next).indexOf(_sentenceEnd);
      at = stop < 0 ? next : from + stop;
      final words = text.substring(from, at), who = lead.namedGroup('who'), said = text.substring(lead.start, at);
      if (_speech.hasMatch(words)) continue;
      String? called(String? name) =>
          _talk.names[name?.toLowerCase()] ?? (who == null ? _addressed(text, before(lead), _talk) : null);
      if (lead.namedGroup('i') != null) {
        final wants = _wants.firstMatch(text.substring(lead.end, at)); // "I'll need you to send it" asks for it
        if (quoted.contains(lead) || _saidLast.hasMatch(words)) {
          add(_For.them, words, said: said);
        } else if (wants != null) {
          add(_For.you, words, name: called(wants[1]), said: said);
        } else {
          add(_leaves(words, verb) ? _For.them : _For.me, words, said: said);
        }
      } else if (lead.namedGroup('we') != null) {
        add(_For.us, words, said: said);
      } else {
        add(_For.you, words, name: called(who), said: said);
      }
    }
    add(_For.nobody, text.substring(at));
    return asks;
  }

  /// Whether the [words] of a promise say [verb] as something to do: "print it", "call Sam and print it".
  bool _promises(String words, String verb) =>
      verb.isNotEmpty &&
      words.toLowerCase().contains(verb) &&
      _pattern('(?:^|, |\\b(?:and|then) )(?:(?:also|just|then|quickly) )?$verb\\b').hasMatch(words);

  /// Whether the [words] of a promise only leave [verb] to someone else: "ask Riley to print it".
  bool _leaves(String words, String verb) =>
      verb.isNotEmpty &&
      words.toLowerCase().contains(verb) &&
      !_promises(words, verb) &&
      _theirs(verb).hasMatch(words);

  /// Someone else doing what [verb] says: "ask Riley to print it", "be out, so the office prints it".
  /// "Call Riley to print it" does not say who prints, and Riley getting the keys is up to the speaker.
  RegExp _theirs(String verb) {
    final who = '(?:$_someone${[for (final name in _talk.words) '|${RegExp.escape(name)}'].join()})';
    return _pattern(
      '(?:\\b(?:ask|tell|remind|expect|wait for)$_word{1,4}? to'
      '|\\b(?:get|up to|(?:send|give|hand|pass|forward|leave|bring) (?:[\\w\'-]+ ){1,6}?to) $who to'
      '|\\b(?:have|let)$_word{1,3}?'
      '${const {'get', 'have', 'know', 'see', 'receive'}.contains(verb) ? '' : '|(?:,|\\b(?:and|but)) $who$_may*'
          '|\\b$who$_may+'
          '|\\b(?:sure|if|whether|once|until|so|that|when|before|after)$_word{1,4}?$_may*'}'
      ') (?<!\\b(?:a|an|the|this|your|my|our|his|her) )$verb(?:e?s)?\\b',
    );
  }

  /// The voice that says [ask], or else the first quote of [line].
  int? _voiceOf(MeetingNoteExcerpt line, [_Ask? ask]) {
    if (!line.hasSource) return null;
    final quotes = line.sourceText.split('\n'), starts = [line.start, ...line.relatedStarts], at = ask?.quote ?? 0;
    if (quotes.length == 1 || quotes.length == starts.length) return _voiceAt(starts[at], quotes[at], part: ask?.said);
    // Quotes that start together share one start.
    for (final start in starts) {
      if (_voiceAt(start, quotes[at], exact: true) case final voice?) return voice;
    }
    return null;
  }

  /// The voice that says [quote] at [start], or the [part] of it that counts when two voices have it now;
  /// null when the words are not there any more. Halves its way to the place: this is asked for every line
  /// of every meeting, and a meeting can have thousands of passages.
  int? _voiceAt(double start, String quote, {String? part, bool exact = false}) {
    final turns = meeting.turns;
    String said(int i) => '${turns[i]['text']}'.replaceAll(_whiteSpace, ' ');
    int? voice(int i) => switch (turns[i]['spk']) {
      final num spk => spk.toInt(),
      _ => null,
    };
    var low = 0, high = turns.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (turns[middle]['start'] case final num at when at <= start + .05) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    bool over(Map<String, dynamic> turn) => switch ((turn['start'], turn['end'])) {
      (final num begin, final num end) => end >= begin && end < start - _nearby,
      _ => false,
    };
    // While two people talk at once, the passage with these words can have started before the last one.
    final near = [
      for (var i = low - 1; i >= 0 && i > low - 7; i--)
        if (i == low - 1 || !over(turns[i])) i,
    ];
    final words = quote.replaceAll(_whiteSpace, ' ').trim();
    if (words.isEmpty) return null;
    for (final i in near) {
      if (said(i).contains(words)) return voice(i);
    }
    if (exact) return null;
    final wider = [...near, for (var i = low; i < turns.length && i < low + 3; i++) i];
    List<String> plain(String text) => _plainWords(text.replaceAll(_noises, ''));
    // The passage was cut in two: whoever begins to say it.
    final begin = ' ${plain(part ?? words).take(4).join(' ')} ';
    for (final i in wider) {
      if (' ${plain(said(i)).join(' ')} '.contains(begin)) return voice(i);
    }
    // A word was corrected since, or the times moved a little: the passage with nearly all of the words.
    final wanted = _plainWords(words).toSet();
    int? best;
    var most = 0;
    for (final i in wider) {
      final shared = _plainWords(said(i)).toSet().intersection(wanted).length;
      if (shared > most && shared * 3 >= wanted.length * 2) (best, most) = (i, shared);
    }
    return best == null ? null : voice(best);
  }
}

Set<String> _aboutWords(String text) => {for (final word in _topicWords(text)) word.toLowerCase()};

final _speakerNumber = RegExp(r'^speaker (\d+)$');
final _guessed = RegExp(r'\s*\?+\s*$');

final _mayPromise = _pattern(r"^i (?:can|could|need to|have to|got to|gotta)$|^i've got to$");

/// Words that urge whoever was meant before them: "I'll make sure to", "could you please".
final _urging = _pattern(r"^(?:please|make sure|be sure|don't forget|remember)\b");
final _fillers = _pattern(',? $_between');

/// Somebody speaking for themselves.
final _forSelf = _pattern(r"\b(?:i|we|me|my|mine|let's)\b");

const _tells = '(?:said|says|told|tells|mentioned|replie[ds]|answered|wrote|writes|texted|e-?mailed|promised)';

/// What stands before "I'll" when the speaker does not promise it: an open quotation mark, "Pat told me",
/// "Pat wrote back, sure,", "I don't think".
final _quoted = _pattern(
  '(?:^|[\\s(])["“][^"”]*\$|(?:^|[\\s(,])[\'‘](?!\\d|(?:cause|cuz|em|til)\\b)(?:[^\'’]|\\b[\'’]\\b)*\$'
  "|\\b(?:$_tells|(?:told|tells) \\w+|(?:was|were|is|he's|she's|they're) like)(?: (?:me|us|him|her|them|you|back|that))*,?"
  '(?: (?:okay|ok|oh|hey|well|yeah|yes|yep|no|sure|fine|great|right|all right|alright|of course|absolutely|so|now|then|and),?)*\$'
  "|\\b(?:don't think|don't believe|doubt|not (?:sure|certain))(?: (?:that|if|whether))?\$",
);

/// What leads up to a promise of the speaker's own: "I told Pat", "like I said,", "as Riley said,", "that said,".
final _ownWords = _pattern(
  "\\b(?:(?:i|we)(?:'ve| have)?(?: \\w+)? $_tells(?: \\w+)?|(?:as|like)(?: \\w+){1,2} $_tells(?: \\w+)?|that(?: being)? said),?(?: that)?\$",
);

/// "I'll send it, she said."
final _saidLast = _pattern('["”,] (?!(?:i|we) )(?:\\w+ )?$_tells(?: (?:me|us))?\$');

/// "I'll need you to send it": the speaker wants it from someone else.
final _wants = _pattern(r"^(?: \w+)?? (?:need|want) (?!to\b)([\w'-]+)");
final _doThat = _pattern(r'^(?:gladly )?(?:do|take|handle|get|have)\b');

/// Who else can do what a promise speaks of, one more word before it, and what "Riley" can be followed by.
const _someone = "you|he|she|they|him|her|them|(?:some|every)(?:one|body)(?: else)?";
const _word = r"(?: (?!(?:i|we|it|me|us|to|and|or|a|an|another|around)\b)[\w'-]+)";
const _may = r"(?: (?:can|could|will|would|should|might|may|(?:has|have|needs|need) to))";

/// After "I'll": something named just before ("do that", "take care of it", "order more"), or nothing at all.
final _sameThing = _pattern(
  r"^(?:(?:gladly )?\w+(?: (?:care|of|out|up|back|over|in|into|on|to|with|for|at|about|you))* (?:it|that|this|them|those|these|him|her|one|more|some)"
  r"(?= *(?:[.,!?;]|$)| (?:to|for|on|in|by|at|from|with|over|out|up|back|off|down|today|tomorrow|tonight|now|then|later|next|before|after|as|when|and|if|so|but|first|again|too|know|one|right|really|soon|a (?:call|ring)|done|ready|sent|\w+ed)\b)|[.!,]|$)",
);
final _sentenceEnd = RegExp(r'[.!?]+(?=\s|$)');

/// Everyone with a confirmed or automatic name, whoever is in the most [meetings] first. [clear] when
/// that one is in clearly more of them than anyone else: most likely the person who records them.
({List<String> names, bool clear}) namedPeople(Iterable<Meeting> meetings) {
  final count = <String, int>{}, spelled = <String, String>{};
  for (final meeting in meetings) {
    final here = {
      for (final MapEntry(key: voice, value: name) in meeting.names.entries)
        if (name.trim().isNotEmpty &&
            !_Talk._numbered.hasMatch(name) &&
            (!meeting.guessed.containsKey(voice) || meeting.automatic.contains(voice)))
          nameKey(name): name.trim(),
    };
    for (final MapEntry(:key, value: name) in here.entries) {
      count.update(key, (n) => n + 1, ifAbsent: () => 1);
      // Of "sam park" and "Sam Park" show the one with capitals, which sorts first.
      spelled.update(key, (other) => name.compareTo(other) < 0 ? name : other, ifAbsent: () => name);
    }
  }
  final keys = count.keys.toList()
    ..sort((a, b) {
      final most = count[b]! - count[a]!;
      return most != 0 ? most : a.compareTo(b);
    });
  final first = keys.isEmpty ? 0 : count[keys.first]!, second = keys.length < 2 ? 0 : count[keys[1]]!;
  return (
    names: [for (final key in keys) spelled[key]!],
    clear: keys.length == 1 || first - second >= 2 && first * 2 >= second * 3,
  );
}
