part of 'meeting_notes.dart';

// What the meeting was about: its title, its parts in order, and the sentences worth reading.
// Everything here is counted from the words that were said. No language model is involved.

// Real words that say nothing about the subject on their own, so no title may use them.
final _vague =
    '''
able absolutely accept actual actually add added adding additional afternoon agree ahead almost alone along alright
amazing answer anybody anymore anyone anyway appreciate ask asked asking available aware awesome away awful bad basic
basically beginning behind believe besides best better big boom boring bother break bring bringing brings brought build
building built bunch call called calling came care case cause certain chance change changed changes changing check
checked checking choose clean clear clearly click close closer coming comes complete completed completely confusing
consider continue correct count couple crazy create created creating cut cuts day deal decide definitely delete depending
depends difference different directly doesn done double drop during early easier easily easy eight either else end ending
enter entire especially etcetera eventually ever everyone exact example exist expect expected explain extra fact
fast feel feels few fifteen fifty figure figured fill final finally find finding fine finish finished five focus follow
following forget forgot forty forward found four free frustrating full fully fun funny further general generally gets
give given gives giving glad goal goes gone gotten great grab guess half hand handle hang happened happy hard hear heard
hello help helped helpful helping helps hey hit hold honestly hope hopefully hour hours huge hundred idea imagine
immediately important include including inside instead interested interesting issue job keep keeping keeps kept knew
knowing knows known large late later leave leaving left less let letting line listen literally live long longer looked
looking looks lose lost lots love main making man manage matter maximum mean meant means mentioned mess middle mind mine
minimum minute minutes miss missed missing moment month months morning mostly move moved moving multiple myself nah
necessarily necessary needed new nice night nine nobody normal normally nope number obviously ones ongoing online open
opened opens opposed option options order original outside overall own part particular past people perfect perfectly
person perspective pick picked piece place plan play plus point points possible possibly potentially pretty previous
probably problem problems properly pull pulled pulling push put puts putting question questions quick quickly quite ran
random read reading ready real reason recently related remember remove rest right rough run running runs sad safe sat
saw say says second seconds see seeing seem seems seen send sends sending sense sent separate seriously set sets setting
seven sit sitting sir situation slightly slow small smaller somehow somewhere soon sort sounds specific
specifically spend spent spot stand start started starting starts stay step stick stop straight strange stupid suggest
super supposed switch takes taken taking talked technically tell telling ten term terms thirty thought thousand threw
throw till times today together told tomorrow tonight took top tough towards tried true turn turned twelve twenty twice
type typically understand understanding understood unless until update updated upset used useful user uses using usual
usually version versus wait waiting walk walked wants watch ways week weekend weird welcome went whatnot whatever whole
wise wonder wondering wonderful won wonders word words work worked working works worried worry worse worst worth wow
write wrong year yesterday yet yours yourself zero cannot couldn didn isn wasn wouldn shouldn aren don
rid charge per itself themselves ourselves yourselves yourself himself herself amongst among across within without
against onto upon near old cheap cheaper faster slower tiny similar bye goodbye correctly hearing speaking comfortable exciting excited impossible technical simple simply single slash dot
dash com www http minus equals plus percent dollars bucks monday tuesday wednesday thursday friday saturday sunday
january february march april june july august september october november december folks dude bro ladies gentlemen
hmm mhm uhh umm ooh aha haha lol god side red green blue yellow orange purple black white light dark pieces
turns girl girls boy boys guy lady eat offering
'''
        .split(_whiteSpace)
        .toSet();

// Subjects that need company: "class list" says less than "lab schedule".
final _broad =
    '''
account area board book box business class classes code computer course courses data date dates details document documents email emails
file files form forms group groups home information item items kids lecture lesson level list lists meeting meetings message money name
names note notes office page pages paper phone process program programs project report reports room school screen section
service space staff state student students stuff system systems teacher teachers team test tests ticket time title topic
training website
'''
        .split(_whiteSpace)
        .toSet();

class _Phrase {
  _Phrase(this.label, this.words);
  String label;
  final List<String> words;

  /// The sentences that say it, once each, in order.
  final List<int> at = [];
  bool asPerson = false, asThing = false;

  double get weight =>
      (words.every(_broad.contains) ? .35 : words.any(_broad.contains) ? .8 : 1) * (words.length > 2 ? 1.25 : 1);
}

const _joining = {'of', 'for'};
final _personBefore = _pattern(
  r"\b(?:ask|tell|told|with|call|email|emailed|text|thank|thanks|hi|hey|mr|mrs|ms|miss|dr|student|teacher|instructor|mister|coach|professor|talk to|spoke to|meet|name is|named)\.? $",
);
final _thingBefore = _pattern(r"\b(?:the|a|an|this|that|our|my|your|their|in|at|on|use|using|into|near|every|new) $");
final _personAfter = _pattern(r"^(?:'s (?:going|gonna|not|been|on|in)|,? (?:said|says|told|asked|wants|wanted|can you|could you|is going|came|mentioned|did|does|got|took|who|just)\b)");

/// Every two- to four-word subject said at least twice, with where it was said. One pass over the words.
List<_Phrase> _phrases(List<_Source> sources, Map<String, int> frequency, Set<String> people) {
  final found = <String, _Phrase>{};
  final said = <String>{};
  final small = <String>{}; // words also written without a capital
  bool subject(String word) =>
      word.length >= 3 &&
      !word.contains("'") &&
      (frequency[word] ?? 0) >= 2 &&
      !_stopWords.contains(word) &&
      !_vague.contains(word) &&
      !people.contains(word);
  for (final (index, source) in sources.indexed) {
    final text = source.text;
    if (!said.add(text.toLowerCase())) continue;
    final tokens = _terms.allMatches(text).toList();
    final lower = [for (final token in tokens) token[0]!.toLowerCase()];
    bool together(int i) => text.substring(tokens[i - 1].end, tokens[i].start).trim().isEmpty;
    final counted = <String>{};
    for (var i = 0; i < tokens.length; i++) {
      if (tokens[i][0] == lower[i]) small.add(lower[i]);
      if (!subject(lower[i])) continue;
      final words = [lower[i]];
      for (var j = i + 1; j < tokens.length && words.length < 3; j++) {
        if (!together(j)) break;
        if (_joining.contains(lower[j]) && words.length == 1 && j + 1 < tokens.length && together(j + 1)) j++;
        if (!subject(lower[j]) || words.contains(lower[j])) break;
        words.add(lower[j]);
        final from = tokens[i].start, to = tokens[j].end;
        final key = text.substring(from, to).toLowerCase().replaceAll(_whiteSpace, ' ');
        if (!counted.add(key)) continue;
        final phrase = found[key] ??= _Phrase(text.substring(from, to).replaceAll(_whiteSpace, ' '), List.of(words));
        phrase.at.add(index);
        // The start of a sentence has a capital of its own: prefer the way it is written inside one.
        if (i > 0 && phrase.label[0] != text[from]) {
          phrase.label = text.substring(from, to).replaceAll(_whiteSpace, ' ');
        }
        if (_capitals.hasMatch(phrase.label)) {
          final before = text.substring(from > 14 ? from - 14 : 0, from);
          if (_thingBefore.hasMatch(before)) phrase.asThing = true;
          if (_personBefore.hasMatch(before) || _personAfter.hasMatch(text.substring(to))) phrase.asPerson = true;
        }
      }
    }
  }
  return [
    for (final phrase in found.values)
      if (phrase.at.length >= 2 &&
          !phrase.asPerson &&
          // Two words nobody writes small and nobody puts "the" before: a first and a last name.
          !(phrase.words.length == 2 &&
              !phrase.asThing &&
              _capitals.hasMatch(phrase.label) &&
              !phrase.words.any(small.contains)))
        phrase,
  ];
}

final _capitals = RegExp(r"^[A-Z][a-z'-]+(?: [A-Z][a-z'-]+)+$");

String _displayTitle(String value) => value[0].toUpperCase() + value.substring(1);

// The purpose someone says out loud. What follows it is the title.
final _explicitTopic = _pattern(
  r"\b(?:(?:our|the|today's) (?:main )?topic (?:is|was)|we(?:'re| are) (?:all )?(?:here|meeting)(?: today)? (?:to|about)(?: (?:discuss|review|talk about|go over))?|today,? (?:we(?:'ll| will|'re going to| are going to|'re gonna)|i(?:'m going to| want to| wanted to|'m gonna)) (?:discuss|review|cover|talk about|go over|look at)|(?:the (?:purpose|goal|point) of|the reason for) (?:this|today's|the|our) (?:meeting|call|session) is(?: to)?(?: (?:discuss|review|talk about|go over))?|(?:today's|this) (?:meeting|discussion|call|session) is about|the focus (?:today|of this meeting) is)\s+([^.!?]{5,160})",
);
final _topicEnd = _pattern(
  r"(?:,| and (?:then|i|we|you|also|see|just|how|what|make|try|kind)\b| so\b| because\b| which\b| that (?:we|i|you)\b| but\b| if\b| with you\b| today\b| real quick\b| a little\b| before\b| uh\b| um\b| you know\b| like\b| right\b).*$",
);

/// The title: the purpose someone stated, else the subject or two that run through the meeting.
String? _title(List<_Source> sources, List<_Phrase> phrases, List<(MeetingTopic, _Phrase)> topics) {
  if (sources.isEmpty) return null;
  final start = sources.first.start;
  final span = sources.last.start - start;
  final useCoverage = span >= 60;
  int section(_Source source) => useCoverage ? (((source.start - start) / span) * 4).floor().clamp(0, 3) : 0;

  for (final source in sources) {
    // A purpose is stated when the meeting starts; later it is one of its parts.
    if (useCoverage && source.start - start > span * .25) break;
    final said = _explicitTopic.firstMatch(source.text)?[1];
    final topic = said?.replaceFirst(_topicEnd, '').trim();
    if (topic == null || topic.length < 5 || topic.split(_whiteSpace).length > 9) continue;
    final terms = {
      for (final word in _topicWords(topic))
        if (!_vague.contains(word.toLowerCase())) word.toLowerCase(),
    };
    if (terms.length < 2) continue;
    if (!useCoverage) return _displayTitle(topic);
    final enough = terms.length < 4 ? 2 : (terms.length + 1) ~/ 2;
    final supportingSections = {
      for (final other in sources)
        if (other != source && terms.where(other.terms.contains).length >= enough) section(other),
    };
    if (supportingSections.length >= 2) return _displayTitle(topic);
  }

  // One that names a part of the meeting is typical of it, not only frequent.
  final titles = {for (final (_, phrase) in topics) phrase};
  final long = sources.length >= 50;
  int turns(_Phrase phrase) => {for (final i in phrase.at) sources[i].turn}.length;
  double worth(_Phrase phrase) {
    final parts = {for (final i in phrase.at) section(sources[i])};
    if (useCoverage && !parts.any((part) => part > 0)) return 0;
    // Said in one breath, or a broad word now and then: the day says more than such a title.
    if (long && turns(phrase) < (phrase.words.any(_broad.contains) ? 4 : 2)) return 0;
    if (sources.length >= 150 && turns(phrase) < 3 && parts.length < 2 && !titles.contains(phrase)) return 0;
    return math.sqrt(phrase.at.length) * (1 + parts.length) * phrase.weight;
  }

  // Words said often are not yet a subject. Once the meeting has parts, their names are the choice, and
  // a broad word ("host name") is no title of a long talk unless a part is about it.
  final parted = long && titles.isNotEmpty;
  final ranked = [
    for (final phrase in phrases)
      if (titles.contains(phrase) || !parted && !(long && phrase.words.any(_broad.contains) && turns(phrase) < 6))
        (phrase, worth(phrase) * (titles.contains(phrase) ? 1.3 : 1)),
  ]..sort((a, b) {
      final score = b.$2.compareTo(a.$2);
      return score != 0 ? score : a.$1.label.compareTo(b.$1.label);
    });
  if (ranked.isEmpty || ranked.first.$2 == 0) return null;
  final first = ranked.first.$1;
  final title = _displayTitle(first.label);
  if (!long) return title;
  for (final (other, score) in ranked.skip(1)) {
    if (score < ranked.first.$2 * .5) break;
    if (turns(other) >= 3 && !other.words.any(first.words.contains)) return '$title · ${other.label}';
  }
  return title;
}

const _outlineFrom = 8 * 60.0;

/// The meeting's parts. A new part starts where the words change most; each is named after a subject
/// typical of it, and a part without one joins its neighbour.
List<(MeetingTopic, _Phrase)> _outline(List<_Source> sources, List<_Phrase> phrases, Map<String, int> frequency) {
  if (sources.isEmpty) return const [];
  final start = sources.first.start;
  final length = sources.last.start - start;
  if (length < _outlineFrom * .95) return const [];

  const slice = 60.0;
  final count = (length / slice).floor() + 1;
  final slices = List.generate(count, (_) => <String, int>{});
  for (final source in sources) {
    final words = slices[((source.start - start) / slice).floor().clamp(0, count - 1)];
    for (final word in source.terms) {
      if ((frequency[word] ?? 0) >= 2 && !_vague.contains(word)) words.update(word, (n) => n + 1, ifAbsent: () => 1);
    }
  }
  final wanted = (length / 420).round().clamp(3, 8);
  final apart = math.max(2, (count / (wanted * 2)).round());
  final gaps = [
    for (var i = apart; i <= count - apart; i++) (i, _likeness(slices, i, math.min(4, apart + 1))),
  ]..sort((a, b) => a.$2.compareTo(b.$2));
  final cuts = <int>[0];
  for (final (at, _) in gaps) {
    if (cuts.length >= wanted) break;
    if (cuts.every((cut) => (cut - at).abs() >= apart)) cuts.add(at);
  }
  cuts.sort();

  var from = 0;
  final parts = <(int, int)>[];
  for (final (i, _) in cuts.indexed) {
    final until = i + 1 < cuts.length ? start + cuts[i + 1] * slice : double.infinity;
    var to = from;
    while (to < sources.length && sources[to].start < until) {
      to++;
    }
    if (to > from) parts.add((from, to));
    from = to;
  }

  final used = <String>{};
  final named = <(int, _Phrase, String?)>[];
  for (final (from, to) in parts) {
    final ranked = <(_Phrase, double)>[];
    for (final phrase in phrases) {
      if (phrase.words.every(used.contains)) continue;
      final here = phrase.at.where((i) => i >= from && i < to);
      if (here.length < 2) continue;
      final share = here.length / phrase.at.length;
      // Said over several minutes, not twice in one breath.
      final minutes = {for (final i in here) sources[i].start ~/ slice}.length;
      final score = math.sqrt(here.length * minutes) / math.sqrt2 * share * phrase.weight * (phrase.words.any(used.contains) ? .6 : 1);
      if (score >= 1) ranked.add((phrase, score));
    }
    ranked.sort((a, b) => b.$2.compareTo(a.$2));
    // A side remark is mentioned twice too. What names a part comes back, or has a sentence that says
    // something about it.
    for (final (phrase, score) in ranked.take(4)) {
      final sentence = _keySentence(sources, from, to, frequency, phrase.words);
      if (sentence == null && score < _comesBack) continue;
      used.addAll(phrase.words);
      named.add((named.isEmpty ? 0 : from, phrase, sentence));
      break;
    }
  }
  if (named.length < 2) return const [];
  return [
    for (final (from, phrase, sentence) in named)
      (MeetingTopic(title: _displayTitle(phrase.label), start: sources[from].start, summary: sentence), phrase),
  ];
}

const _comesBack = 1.5;

/// How alike the words are just before and just after slice [at] (0: nothing in common).
double _likeness(List<Map<String, int>> slices, int at, int reach) {
  Map<String, int> sum(int from, int to) {
    final words = <String, int>{};
    for (var i = math.max(0, from); i < math.min(slices.length, to); i++) {
      slices[i].forEach((word, n) => words.update(word, (old) => old + n, ifAbsent: () => n));
    }
    return words;
  }

  final before = sum(at - reach, at), after = sum(at, at + reach);
  var shared = 0.0, a = 0.0, b = 0.0;
  before.forEach((word, n) {
    a += n * n;
    shared += n * (after[word] ?? 0);
  });
  for (final n in after.values) {
    b += n * n;
  }
  return a == 0 || b == 0 ? 0 : shared / math.sqrt(a * b);
}

final _outcome = _pattern(
  r"\b(?:the (?:main |biggest |real |only )?(?:problem|issue|challenge|goal|risk|plan|solution|recommendation|priority|idea|difference|deadline|budget|next step)|we (?:need|have) to|the reason|in order to|responsible for|so that|starting|from now on|instead of|is due|costs?|requires?|depends on)\b",
);
// A sentence that points back at the one before it cannot be read on its own.
final _pointsBack = _pattern(
  r"^(?:it|its|it's|that|that's|thats|this|this's|these|those|they|they're|they've|they'll|them|he|he's|she|she's|his|her|him|their|there|there's|here|here's|because|which|who|whose|where|when|then|than|or|if|as|like|what|what's|same|one|some|another|either|neither|even|also|just|not|no|yes|yeah|okay|right|i|i'm|i've|i'll|i'd|you|you're|you'll|you've|you'd|let|let's|to|for|with|of|in case|sorry|thank|thanks|hey|hi|hello|good|great|nice|wow|oh|ah|well|sometimes|maybe|both|currently|definitely|hopefully|should|partially|keep|don't|do|does|did|on that|at that|after (?:all )?that|in the meantime|based off|ourselves|similar|whenever|in between|between these|cause|more|most of|a lot of|lots|my|your|old|based|mine|was|were|needs?|trying|sure|lastly|the first time|the question is|the best way|how|still|depending|instead|out of|did|track|kind of|sort of|so|is|are|could|would|has|have|had|at least|looks?|the reason (?:why )?i)\b",
);
// Starts with what it is about: "The van", "Our budget", "Riley needs".
final _namesSubject = RegExp(
  r"^(?:(?:The|A|An|Our|We|We've|We're|Every|Each|All|Students|People|Staff|Teachers) |[A-Z][\w'-]+(?: [\w-]+){0,2} (?:is|are|was|has|have|needs?|will|can|starts?|ends?|costs?|goes|must)\b)",
);
final _hasVerb = _pattern(
  r"\b(?:is|are|was|were|has|have|had|will|won't|can|can't|could|should|would|must|needs?|does|did|do|don't|doesn't|wants?|starts?|costs?|goes|gets?|makes?|takes?|works?|\w+ed)\b|'(?:re|ve|ll)\b|\b(?:it|that|he|she|there|what|who|where|here|how|let)'s\b|'s (?:going|gonna|not|been|\w+ing)\b",
);
// What someone still wants to know a week later: how much and when, what has to happen, what went wrong.
final _figure = _pattern(
  r"\$ ?\d|\b(?:costs?|fees?|owes?|budget|price|refund\w*)\b|\b(?:\d[\d,.:]*|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fifteen|twenty|thirty|forty|fifty|sixty|ninety|hundred|thousand)\b(?:%| percent\b|(?:-| )[a-z]{3,})|\b(?:january|february|march|april|june|july|august|september|october|november|december|mondays?|tuesdays?|wednesdays?|thursdays?|fridays?|saturdays?|sundays?|(?:next|every|per|once a|twice a) (?:day|week|month|year|quarter|semester))\b",
);
final _rule = _pattern(
  r"\b(?:must|ability to|requires?|required|requirements?|needs? to|ha(?:s|ve) to|should|not allowed|allowed|maximum|minimum|at least|at most|no longer|instead of|eligible|responsible|officially|policy|rule|deadline|due|only|starting|from now on|not going to|never going to|won't|can't|cannot|the (?:first|next|last) step|recommend\w*|the best|the most|cheaper|faster)\b",
);
final _trouble = _pattern(
  r"\b(?:problems?|issues?|risks?|because|so that|the reason|due to|broken|fail\w*|missing|wrong|mistakes?|errors?|lost|losing|delayed|too (?:many|much|few|late|slow|long|expensive)|not (?:enough|working|ready|pulling|showing|syncing)|doesn't|didn't|isn't|aren't|laggy|slow|complain\w*|worried|audit\w*|fixed|solved|saves?|improve[sd]?)\b",
);
// Talk that is over once it is said: a joke, a scene acted out, a greeting, what happens next on the screen.
final _chatter = _pattern(
  r"\b(?:or whatever|and whatnot|whatnot|kind of thing|and all that|or something|hey|wow|oh|haha|lol|sorry|i don't know|i'm not sure|joke|joking|kidding|funny|hilarious|damn|hell|crap|piss\w*|today's (?:agenda|topic|word)|yesterday's|good (?:morning|afternoon|evening)|welcome (?:back|to)|raise your hand|let's say|say like|i'm like|be like|was like|were like|blah|of them)\b|, say\b|\b(?:because of|like|about|with|for) (?:that|this|it)[.!]?$|^(?:a|an|the|some) \w+ (?:walks|comes|brings|calls|shows|sits|goes) |\b(?:look|goes|like|no|yeah),",
);
final _walkthrough = _pattern(
  r"\b(?:we're|we are|you're|i'm) (?:just |not )?(?:going to|gonna) (?:do|look|see|talk|go|start|put|type|call|say|click|open|run|have|get|take|try|learn|cover|be|add|walk|show)\b|\bwe'll (?:do|look|see|talk|go|start|have|get|take|try)\b",
);
// Two sentences the speech model ran together.
final _joined = RegExp(r"[a-z,] (?:It|It's|We|We're|Yeah|Yes|No|Okay|Alright|So|And|But|They|The|This|That|You|If|For|To|Do|He|She|There|Is|Are|Should|Technically)\b");
final _startsLow = _pattern(r"^(?:\w+ing (?:the|a|an|it|this|that|these|those|our|your|my|their|all|some|by)\b|having\b|once\b|since\b|before\b|after\b|see\b|kinda\b|typically\b|interesting\b|people\b|everybody\b|probably\b|automatically\b)");
final _hedged = _pattern(
  r"\b(?:sort of|kind of|some kind|a little bit|i guess|pretty much|type of|whatever|super|you guys|(?<!(?:look|looks|looked|feel|feels|sound|sounds|seem|seems|is|are|something|act) )like (?:a|an|the|they|we|you|it|this|that|\d+))\b|^(?:\w+ ){0,3}(?:these|those)\b",
);
final _somebody = _pattern(r"\b(?:he|she|him|her|he's|she's|i|i'm|i've|i'll|i'd|me)\b");
final _story = _pattern(r"\b(?:used to|we had|we've had|they had|back then|back when|one time|the other day|last time|years ago|remember)\b");
final _loose = _pattern(
  r"\b(?:you know|i mean|kind of|sort of|like,|uh|um|whatever|stuff|thing|things|blah|gonna|wanna|or something|and everything|right here|over here|this one|that one|he|she|i|i'm|i'll|it|that|this|they|them|my|me|you|your|like|just|really|yeah|exactly|here|there|crazy)\b",
);

/// How well a sentence reads alone, 0 when it does not, and the sentence without its false start.
/// Worked out once: the key points and the parts both ask.
(double, String) _standing(_Source source, Map<String, int> frequency, {bool short = false}) {
  if (source.alone case final known?) return known;
  if (source.text.endsWith('?') || source.terms.length < 2) return source.alone = (0, '');
  final line = _tidyLine(source.text);
  return source.alone = (_reads(source, line, frequency, short), line);
}

double _reads(_Source source, String line, Map<String, int> frequency, bool short) {
  final length = line.split(_whiteSpace).length;
  if (length > 34 || length < (short ? 4 : 7) || _pointsBack.hasMatch(line) || _chatter.hasMatch(line) || _joined.hasMatch(line)) return 0;
  final subjects = source.terms.where((word) => !_vague.contains(word)).toList();
  if (subjects.length < 2) return 0;
  var weight = 0.0;
  for (final word in subjects) {
    weight += math.sqrt(math.min(frequency[word] ?? 0, 12)) * (_broad.contains(word) ? .7 : 1);
  }
  weight /= math.sqrt(subjects.length + 2);
  if (_outcome.hasMatch(line)) weight *= 1.4;
  if (_namesSubject.hasMatch(line)) weight *= 1.5;
  if (_rationale.hasMatch(line)) weight *= 1.15;
  if (_blocker.hasMatch(line) || _progress.hasMatch(line) || _symptom.hasMatch(line)) weight *= 1.2;
  final telling = [_figure, _rule, _trouble].where((sign) => sign.hasMatch(line)).length;
  weight *= const [.5, 1.2, 1.5, 1.7][telling];
  if (_startsLow.hasMatch(line)) weight *= .5;
  if (_somebody.hasMatch(line)) weight *= .6;
  if (_hedged.hasMatch(line)) weight *= .6;
  if (_showing.hasMatch(line) || _walkthrough.hasMatch(line)) weight *= .4;
  if (_story.hasMatch(line)) weight *= .6;
  if (_conditional.hasMatch(line)) weight *= .6;
  if (!_hasVerb.hasMatch(line)) weight *= .3; // a list or a scrap, not a statement
  if (!RegExp(r'[.!]$').hasMatch(line)) weight *= .6; // cut off in the middle
  return weight / (1 + 2.5 * _loose.allMatches(line).length / length) * (length > 28 ? .7 : 1);
}

/// The best short sentence [about] a part, between two places. Null when none reads well alone: the
/// title says enough then.
String? _keySentence(List<_Source> sources, int from, int to, Map<String, int> frequency, List<String> about) {
  String? best;
  var most = 0.0;
  for (var i = from; i < to; i++) {
    final source = sources[i];
    if (source.text.length > 160 || !about.any(source.terms.contains)) continue;
    final (score, line) = _standing(source, frequency);
    if (score > most && score >= _worthReading * .4 && (_namesSubject.hasMatch(line) || _outcome.hasMatch(line))) (best, most) = (line, score);
  }
  return best;
}

/// The sentences worth reading a week later, at most [most], from all over the meeting. A meeting that
/// has only two gets two: a weak line hides the good ones.
List<_Source> _keyPoints(List<_Source> pool, Map<String, int> frequency, int most, {bool alone = false}) {
  if (pool.isEmpty) return const [];
  final start = pool.first.start;
  final span = pool.last.start - start;
  final int sections = span <= 0 ? most : (span / 480).ceil().clamp(math.min(3, most), most).toInt();
  final short = pool.length <= 6;
  // Words come back less in a short talk, so its best sentences score lower.
  final enough = short ? 0.0 : _worthReading * math.min(1, math.sqrt(pool.length / 80));
  final ranked = <(int, int, double)>[];
  for (final (i, source) in pool.indexed) {
    final (score, _) = _standing(source, frequency, short: short);
    // Two weaker ones are still better than an empty summary.
    if (score <= enough * (alone ? .35 : .65)) continue;
    final offset = span > 0 ? (source.start - start) / span : i / pool.length;
    ranked.add((i, (offset * sections).floor().clamp(0, sections - 1), score));
  }
  ranked.sort((a, b) {
    final order = b.$3.compareTo(a.$3);
    return order != 0 ? order : a.$1.compareTo(b.$1);
  });
  final picked = <int>[];
  final from = List.filled(sections, 0);
  for (final (i, section, score) in ranked) {
    if (picked.length == sections || score < enough && picked.length >= 2) break;
    final terms = pool[i].terms;
    if (from[section] == 2 || picked.any((other) => terms.intersection(pool[other].terms).length * 2 > terms.length)) continue;
    from[section]++;
    picked.add(i);
  }
  return [for (final i in picked..sort()) pool[i]];
}

const _worthReading = 3.0;
