part of 'meeting_notes.dart';

// Who has to do a follow-up. The summary, the lists, the filters, the counts and copied text all ask
// here, and get the names the voices have now: a line keeps the names of the day it was written, and
// people name a voice, or correct a wrong name, days later.

/// How names are compared: capitals and double spaces do not make someone else of a person.
String nameKey(String name) => name.trim().toLowerCase().replaceAll(_whiteSpace, ' ');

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

/// Whom a few words of a quote are for: "I'll", "we need to", "can you" or "Riley will", else nobody.
enum _For { me, us, you, nobody }

typedef _Ask = ({int quote, _For whom, String? name, bool again, Set<String> about});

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
    if (owner == null) return _fromWords(line);
    if (owner.isEmpty) return null; // someone took the name off
    // The app itself puts the speaker's name on "I'll send it". Also kept or edited, that line belongs
    // to the voice, whatever it is called now.
    if (owner == line.speaker?.trim() && (!line.touched || _forSelf.hasMatch(line.sourceText))) {
      if (_voice(_voiceOf(line)) case final who?) return who;
    }
    // A language model names a voice without a name as the transcript does.
    return line.touched || _speakerNumber.hasMatch(nameKey(owner)) ? _typed(owner) : _called(owner) ?? _fromWords(line);
  }

  /// Who said [line], to show for one that nobody has. Null when it was typed, or nobody can tell any more.
  FollowUpPerson? saidBy(MeetingNoteExcerpt line) =>
      line.hasSource ? _voice(_voiceOf(line)) : _called(line.speaker);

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

  /// Whoever the meeting calls [name] now: a sure name before one that is only suggested.
  FollowUpPerson? _called(String? name) {
    final key = nameKey(name ?? '');
    if (key.isEmpty) return null;
    final found = [
      for (final MapEntry(key: voice, value: other) in meeting.names.entries)
        if (nameKey(other) == key) ?_voice(int.tryParse(voice)),
    ];
    return found.where((who) => !who.guess).firstOrNull ?? found.firstOrNull;
  }

  /// A name someone typed or picked counts as it is. "Speaker 3" is the voice with that number.
  FollowUpPerson _typed(String name) {
    final key = nameKey(name);
    final number = int.tryParse(_speakerNumber.firstMatch(key)?[1] ?? '');
    if (number != null && number > 0 && number <= _voices.length) return _voice(_voices[number - 1])!;
    final spelled = meeting.names.values.where((other) => nameKey(other) == key).firstOrNull ?? name;
    return FollowUpPerson(spelled.trim().replaceAll(_whiteSpace, ' '), everyone: _everyone);
  }

  /// From what was said: "I'll send it" is for the voice saying it, "Riley, can you send it?" for Riley,
  /// and "we need to send it" for nobody in particular.
  FollowUpPerson? _fromWords(MeetingNoteExcerpt line) {
    if (!line.hasSource) return null;
    final quotes = line.sourceText.split('\n'); // a language model can cite several people
    final asks = [for (final (i, quote) in quotes.indexed) ..._asks(i, quote)];
    final real = [for (final ask in asks) if (ask.whom != _For.nobody) ask];
    // "I'm out on Friday, can you send the budget?" holds two: take the one this line is about.
    final about = _aboutWords('${line.summary ?? ''} ${line.text}');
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
    // Reworded until no word is left: still about the one promise there is.
    if (best == null && quotes.length == 1 && real.every((ask) => ask.whom == _For.me)) best = real.firstOrNull;
    if (best?.whom == _For.me) return _voice(_voiceOf(line, best!.quote));
    if (best?.name case final name?) return _called(name);
    // "Can you print the map?", then "Sure, I'll do that." from someone else. "We need to print it" can
    // also be answered by whoever said it.
    var asking = best?.whom == _For.you ? _voiceOf(line, best!.quote) : null;
    for (final ask in best == null ? asks : asks.skip(asks.indexOf(best) + 1)) {
      if (!ask.again) continue;
      if (ask.name case final name?) return _called(name);
      final voice = _voiceOf(line, ask.quote);
      if (ask.whom == _For.you) asking = voice;
      if (ask.whom == _For.me && voice != asking) return _voice(voice);
    }
    return null;
  }

  /// Every promise and request in a quote, up to where its sentence ends, and the words in between.
  List<_Ask> _asks(int quote, String said) {
    final text = said.replaceAll(_noises, '');
    String before(RegExpMatch lead) => text.substring(0, lead.start).trimRight();
    int after(RegExpMatch lead) => _fillers.matchAsPrefix(text, lead.end)?.end ?? lead.end;
    final leads = <RegExpMatch>[];
    for (final lead in _talk.leads.allMatches(text)) {
      if (_notNow.hasMatch(before(lead))) continue;
      // "I can send it" is an offer, "I can see why" is not.
      if (_mayPromise.hasMatch(lead[0]!) && _talk.ask.matchAsPrefix(text, lead.start) == null) continue;
      // "I'll make sure to send it" is one promise, "could you please send it" one request.
      if (leads.isNotEmpty && _urging.hasMatch(lead[0]!) && lead.start <= after(leads.last)) continue;
      leads.add(lead);
    }
    final asks = <_Ask>[];
    void add(_For whom, String words, [String? name]) => asks.add((
      quote: quote,
      whom: whom,
      name: name,
      again: whom != _For.nobody && _sameThing.hasMatch(words),
      about: _aboutWords(words),
    ));
    var at = 0;
    for (final (i, lead) in leads.indexed) {
      add(_For.nobody, text.substring(at, lead.start));
      final next = i + 1 < leads.length ? leads[i + 1].start : text.length;
      final from = math.min(after(lead), next), stop = text.indexOf(_sentenceEnd, from);
      at = stop < 0 ? next : math.min(stop, next);
      final words = text.substring(from, at), who = lead.namedGroup('who');
      if (_speech.hasMatch(words)) continue;
      if (lead.namedGroup('i') != null) {
        add(_For.me, words);
      } else if (lead.namedGroup('we') != null) {
        add(_For.us, words);
      } else {
        add(_For.you, words, who == null ? _addressed(text, before(lead), _talk) : _talk.names[who.toLowerCase()]);
      }
    }
    add(_For.nobody, text.substring(at));
    return asks;
  }

  /// The voice that says quote number [quote] of [line].
  int? _voiceOf(MeetingNoteExcerpt line, [int quote = 0]) {
    if (!line.hasSource) return null;
    final quotes = line.sourceText.split('\n'), starts = [line.start, ...line.relatedStarts];
    if (quotes.length == 1 || quotes.length == starts.length) return _voiceAt(starts[quote], quotes[quote]);
    // Quotes that start together share one start.
    for (final start in starts) {
      if (_voiceAt(start, quotes[quote], exact: true) case final voice?) return voice;
    }
    return null;
  }

  /// The voice that says [quote] at [start]; null when the words are not there any more. Halves its way
  /// to the place: this is asked for every line of every meeting, and a meeting can have thousands of passages.
  int? _voiceAt(double start, String quote, {bool exact = false}) {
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
    // While two people talk at once, the passage with these words can have started before the last one.
    final near = [for (var i = low - 1; i >= 0 && i > low - 7; i--) i];
    final words = quote.replaceAll(_whiteSpace, ' ').trim();
    if (words.isEmpty) return null;
    for (final i in near) {
      if (said(i).contains(words)) return voice(i);
    }
    if (exact) return null;
    // A word was corrected since, or the times moved a little: the passage with nearly all of the words.
    final wanted = _plainWords(words).toSet();
    int? best;
    var most = 0;
    for (final i in [...near, for (var i = low; i < turns.length && i < low + 3; i++) i]) {
      final shared = _plainWords(said(i)).toSet().intersection(wanted).length;
      if (shared > most && shared * 3 >= wanted.length * 2) (best, most) = (i, shared);
    }
    return best == null ? null : voice(best);
  }
}

Set<String> _aboutWords(String text) => {for (final word in _topicWords(text)) word.toLowerCase()};

final _speakerNumber = RegExp(r'^speaker (\d+)$');

final _mayPromise = _pattern(r"^i (?:can|could|need to|have to|got to|gotta)$|^i've got to$");

/// Words that urge whoever was meant before them: "I'll make sure to", "could you please".
final _urging = _pattern(r"^(?:please|make sure|be sure|don't forget|remember)\b");
final _fillers = _pattern(',? $_between');

/// Somebody speaking for themselves.
final _forSelf = _pattern(r"\b(?:i|we|let me|let's)\b");

/// After "I'll": something named just before ("do that", "take care of it", "order more"), or nothing at all.
final _sameThing = _pattern(
  r"^(?:(?:gladly )?\w+(?: (?:care|of|out|up|back|over|in|into|on|to|with|for|at|about|you))* (?:it|that|this|them|those|these|him|her|one|more|some)"
  r"(?= *(?:[.,!?;]|$)| (?:to|for|on|in|by|at|from|with|over|out|up|back|off|down|today|tomorrow|tonight|now|then|later|next|before|after|as|when|and|if|so|but|first|again|too|know|one|right|really|soon|a (?:call|ring))\b)|[.!,]|$)",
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
