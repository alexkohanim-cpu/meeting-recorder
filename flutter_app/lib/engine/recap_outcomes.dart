part of 'meeting_notes.dart';

RegExp _pattern(String pattern) => RegExp(pattern, caseSensitive: false);

final _rationale = _pattern(
  r'\b(?:because|the reason|so that|to avoid|the risk|this means|the priority|the problem|depends on|blocked by|as a result)\b',
);
final _uncertain = _pattern(
  r"\b(?:might|would have|haven't|hasn't|hadn't|not sure|whether|didn't|could have|might have|never agreed|not yet|heard that|not saying|not decided|thought we|thought that|are unsure|not clear|don't think|was wondering)\b",
);
final _deferred = _pattern(
  r"\b(?:we (?:decided to |agreed to )?(?:defer|postpone|table|put off|revisit)\b|we (?:deferred|postponed|tabled)|let's (?:defer|postpone|table|revisit)|not make a decision (?:right now|today)|decision (?:was |is )?(?:deferred|postponed))\b",
);
final _recommendation = _pattern(
  r"^(?:(?:so|well|and|but)[, ]+)*(?:(?:i|we) (?:recommend|suggest|propose)|my recommendation is|we should|i think we should)\b",
);
final _informalDecision = _pattern(
  r"^(?:(?:so|okay|and|but|well|right|yeah|now)[, ]+)*(?:we(?:'ve| have)? decided (?:this|the|it|we|not to)|we(?:'re| are) (?:going with|sticking with|all in agreement that)|we(?:'ve| have) agreed (?:on|to|that)|the final choice is|the plan is now)\s+",
);
final _questionIntent = _pattern(
  r"\b(?:approve|own|responsible|review|sign off|decide|confirm|approval|access|deliver|pay|fund|budget|cost|schedule|deadline|due|assign|handle|need|available|complete|submit|send|resolve|replace|fix|cover|support|ready|change|start|finish|remain|allow|require|manage|choose|order|contact|lead|take over|next step|follow up)\w*\b",
);
bool _isOpen(String text) =>
    _question.hasMatch(text) ||
    (_openQuestion.hasMatch(text) &&
        _questionIntent.hasMatch(text) &&
        _topicWords(text).length >= 2 &&
        text.split(_whiteSpace).length >= 4);
final _openQuestion = _pattern(
  r"^(?:(?:so|well|and|but|then)[, ]+)*(?:who|what|where|when|why|which|how|can (?:we|you|the)|should (?:we|the)|do we need|is there|will (?:we|the))\b",
);
final _resolved = _pattern(
  r"\b(?:the answer is|confirmed that|is responsible for|will handle|is scheduled for|is due|will deliver|has approved|will be ready|is assigned to)\b",
);
final _date = _pattern(
  r'\b(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday|tomorrow|today|next week|\d{1,2}/\d{1,2})\b',
);
final _lead = _pattern(r"^(?:(?:so|well|and|but|okay|ok|yeah|um|uh|alright|all right|actually|basically|exactly|oh|right,|now,|like,|also,|then,|yes,|no,|see,|again,|honestly|instead,|technically|unfortunately|i think that|you know)[, ]+)+");
final _ratified = _pattern(
  r"^(?:(?:okay|so|yeah|yes|all right),? )*(?:agreed|approved|motion carried|let's do (?:that|it)|that's what we decided|that's what we(?:'ll| will|'re going to|'re gonna) do)[.!]*$",
);

Set<String> _subjects(String text) => _topicWords(text.toLowerCase())
    .map((word) => word == 'drafted' || word == 'drafting' ? 'draft' : word)
    .where(
      (w) =>
          !const {
            'send',
            'share',
            'approve',
            'approved',
            'confirm',
            'decide',
            'reporting',
            'probably',
            'review',
            'handle',
            'check',
            'schedule',
            'recommend',
            'suggest',
            'deliver',
            'responsible',
          }.contains(w) &&
          !_date.hasMatch(w),
    )
    .toSet();

String _clean(String text) {
  final clean = text.replaceFirst(_lead, '').trim();
  return clean.isEmpty ? text : clean[0].toUpperCase() + clean.substring(1);
}

/// Something somebody promised to do or was asked to do.
class _Task {
  _Task(this.verb, this.line, this.score, {this.mine = false, this.owner, this.due});
  final String verb, line;
  final double score;

  /// So clear that what is said around it does not matter.
  bool get sure => due != null || score >= _enough + 1.7;

  /// Said with "I": the speaker does it.
  final bool mine;

  /// The day it is due, when the promise itself names one.
  final DateTime? due;

  /// The person it was asked of, when that is one of the meeting's names.
  final String? owner;
}

/// What the rules need to know about the whole meeting.
class _Talk {
  _Talk(this.meeting, List<_Source> sources) : end = sources.isEmpty ? 0 : sources.last.start {
    final taken = <String>{};
    for (final name in meeting.names.values) {
      if (_numbered.hasMatch(name)) continue;
      final full = name.trim().toLowerCase();
      final parts = full.split(_whiteSpace);
      if (parts.first.length < 2) continue;
      words.addAll(parts);
      names[full] = name.trim();
      // Two people with the same first name: nobody can tell which one was meant.
      if (names.containsKey(parts.first) && names[parts.first] != name.trim()) taken.add(parts.first);
      names[parts.first] = name.trim();
    }
    taken.forEach(names.remove);
  }
  static final _numbered = _pattern(r'^(?:speaker|voice|person|unknown)\b|\?|^\W*$');

  final Meeting meeting;
  final double end;

  late final RegExp ask = _askPattern(names.keys);

  /// Where somebody starts to promise or ask, whatever it is about: "I'll", "can you", "Riley will".
  late final RegExp leads = _pattern("\\b${_leads(names.keys)}\\b(?!'t| not\\b| never\\b| know\\b)");

  /// "sam" and "sam park" to "Sam Park".
  final Map<String, String> names = {};
  final Set<String> words = {};

  /// The next passage is the same person with more to say.
  bool goesOn(_Source source) {
    if (source.turn + 1 >= meeting.turns.length) return false;
    final next = meeting.turns[source.turn + 1];
    return next['spk'] is num &&
        '${(next['spk'] as num).toInt()}' == source.voice &&
        '${next['text']}'.split(_whiteSpace).length > 8;
  }

  /// What other people say in the [seconds] after [source], up to three passages. Null when nobody
  /// knows who is talking.
  List<String>? replies(_Source source, {double seconds = 40, int most = 3}) {
    if (source.voice == null) return null;
    final turns = meeting.turns;
    final heard = <String>[];
    for (var i = source.turn + 1; i < turns.length && heard.length < most; i++) {
      final at = turns[i]['start'], spk = turns[i]['spk'], text = turns[i]['text'];
      if (at is num && at - source.end > seconds) break;
      if (spk is num && '${spk.toInt()}' != source.voice && text is String) heard.add(text);
    }
    return heard;
  }
}

const _doing =
    r"send|e-?mail|mail|text|call|ask|check with|check in with|check on|check|set up|schedule|reschedule|book|order|update|fix|write up|write|share|create|add|review|follow up|talk to|talk with|speak with|speak to|meet with|get back to|get (?!into|through|to|back|rid|on|in|out|over|up|it|this|of|there)[a-z]+ (?:the|a|an|that|those|some|access|set up)|get (?:the|a|an|my|your|his|her|their|those|these|some)|pull|enter|change|adjust|provide|look at|see if|see whether|track down|pass along|pass on|leave|sit down with|work with|run (?:it|that|this) by|meet (?:on|again|next|this)|get with|get in touch|reach out|reach back out|touch base|find out|figure out|look into|look up|print|sign up|sign|submit|move|test|bring|buy|purchase|pay|post|invite|remind|contact|forward|upload|draft|prepare|finish|complete|confirm|document|install|replace|set aside|put together|put in|put|turn in|fill out|let (?:him|her|them|you|us|me|[a-z]+) know|give (?!it\b)[a-z]+ (?:a|an|the|those|these|access|some|credit)|make sure|make copies|make (?:a|an|the|those|some|another)|pick up|drop off|deliver|register|enroll|cancel|approve|assign|remove|publish|research|work on|clean up|organize|take care of|build|export|revise|edit|request|notify|transfer|combine|come up with|bring up|write down|respond|reply|verify|swap|label|arrange|reserve|introduce|announce|generate|gather|collect|drop|hand out|scan|attach|design|repair|measure|count|compare|translate|paint|host|pack|bake|cook|double check with|double check|loop in|tell";
const _between =
    r"(?:(?:also|just|then|probably|definitely|actually|still|really|quickly|go ahead and|try to|try and|be sure to|go and|have to|need to|want to|like|please|personally|at least|all|so|uh|um|now|gonna|going to|start by|either|basically|kind of|sort of|maybe|obviously|sit down and|get together and|be able to|make sure to|make sure you|make sure that you),? )*";

/// Every way of promising or asking, with the [names] of this meeting ("Riley will ...").
String _leads(Iterable<String> names) =>
  '(?:(?<i>i\'ll|i will|i\'m going to|i am going to|i\'m gonna|i\'m about to|i need to|i have to|i\'ve got to|i got to|i gotta|let me|i can|i could)'
  '|(?<we>we\'ll|we will|we need to|we have to|we\'ve got to|we got to|we gotta|we\'re going to|we are going to|we\'re gonna|let\'s)'
  '|(?<you>can you|could you|would you|will you|please|you need to|you\'ll need to|you have to|make sure (?:to|you|that you)|be sure to|don\'t forget to|remember to|i need you to|i want you to|i\'d like you to|if you could|if you can|you can|you could|you guys can|you should|you might want to|you\'ll want to|you want to)'
  '|(?<who>${names.isEmpty ? '(?!)' : names.map(RegExp.escape).join('|')})(?:\'s going to|\'s gonna| is going to| is gonna| will|\'ll| needs to| has to| can you| could you| please))';

RegExp _askPattern(Iterable<String> names) => _pattern('\\b${_leads(names)} $_between(?<verb>$_doing)\\b');
final _actionItem = _pattern(r"\baction items?\b(?: (?:for|is|are|here|would be|to)\b)*[:,]? *");

// Words that get something to somebody, or ask somebody for something: nearly always a real task.
final _reaches = _pattern(
  r"^(?:send|e-?mail|mail|text|call|ask|check with|double check with|check in with|set up|schedule|reschedule|book|order|follow up|talk to|talk with|speak with|speak to|meet with|get back to|get with|get in touch|reach out|reach back out|touch base|find out|look into|print|submit|buy|purchase|pay|invite|remind|contact|forward|upload|draft|prepare|let \w+ know|give|put together|register|reserve|announce|cancel|notify|request|deliver|drop off|pick up|arrange|loop in|post|sign up|fill out|turn in|research|share)\b",
);
final _doable = _pattern('^(?:$_doing)\$');
final _hands = _pattern(r"^(?:send|share|e-?mail|forward)\b");

// Before the promise: it is a condition, a quote, or part of a story.
final _notNow = _pattern(
  r"(?:\b(?:if|when|whenever|unless|suppose|until|before|after|where|what|how|why|who|which|that|because|cause|once|than|whether|while|say|said|says|like|goes|go|told|tell|thinking|thought|not|don't|doesn't|didn't|never|as|so that|in case|used to|where|places|way|things?|stuff|all|everything|anything|time|times)[, ]*(?:(?:okay|oh|hey|well|yeah|yes|no|okay|so|now|then|just|do is|and),? *)?)$",
);
final _hypothetical = _pattern(
  r"\b(?:if|suppose|imagine|let's say|say you|hypothetically|turned into|would have|used to|back then|in the past|for example|for instance|i was|he was|she was|they were|i remember|i thought|wish)\b",
);
final _general = _pattern(
  r"\b(?:every time|always|usually|typically|normally|anytime|each time|most of the time|sometimes|in general|at a certain point|in order (?:to|for)|whatever|any of|whoever|never)\b",
);
final _showing = _pattern(
  r"\b(?:screen|right here|over here|this one|that one|in here|on here|up here|down here|right there|over there|click|clicking|button|scroll|tab|drop-?down|this is|here's|you'll see|you see|real quick|real fast|right now|a second|one second|this right|slide|zoom)\b",
);
final _speech = _pattern(
  r"^(?:(?:ask|tell|show|bring|remind) (?:you|you guys|everybody|everyone|us|me|yourself|myself)\b|let (?:you|everybody|everyone|me|us) (?:guys )?(?!know\b)|let me know\b|(?:give|get|send|share|text|call|email|leave) (?:you guys|you|everybody|everyone|us|me)(?: (?:all|over|with))?(?: (?:a|an|this|that|the|one|some|something|it))?(?: (?:quick|little|good|another|bit|of))*(?:$| (?:question|example|idea|story|secret|background|context|overview|thing|things|minute|minutes|second|seconds|heads|break|run|hint|options?|time|points?|chance|opportunity|sense|scenario|to|on)s?\b)|ask (?:a|the|this|that|another|one|my) (?:\w+ )?questions?|call (?:it|that|this|those|these)\b|call (?:them|him|her|you) (?:a|an|the|my)|talk to you\b|pay attention|move (?:along|around|ahead|through|up|down)|get (?:the|a|an) (?:idea|point|sense|feel|hang)|see if (?:you|i|we|it|that|this)\b|look at (?:it|that|this|the next|one|you|how|what)\b|change (?:it|that|this|gears|topics?)\b|pull (?:it|that|this|up)\b|leave (?:it|that|this|you|room)\b|work on (?:it|that|this|these|those|your own)$|add (?:to that|something|one)|share (?:my|the|this) (?:screen|desktop)|bring up (?:my|the|a|this|that)|put (?:it|that|this) (?:this way|in|on|up|there)|finish (?:my|this|that) (?:thought|sentence)|try to explain|make (?:a|the|another) (?:point|comment|note|joke)|move on|move forward|move to the next|check (?:this|that|it|these|those)?\s*(?:out)?$|tell (?:you|you guys|me|us))\b",
);
final _emptyTask = _pattern(
  r"^(?:it|that|this|those|these|them|one|some|him|her|you|me|us|something|everything|anything|things?|stuff|a|an|the|and|or|to|for|in|on|up|with|of|there|here|now|again|too|so|myself|out|all|back|over|real quick|quickly|first|later|today|then|right|okay|yeah|know|if|we|i|can|do|is|what|how|because|just|get|go|like|see|be|have|not|maybe|will|sure|make|same|way|more|little|bit|down|off|guys|whatever|kind|sort|about|from|at|as|other|another|also|thing|whole|really|actually|stuff|good|well|want|need|when|they|he|she|your|my|our|their|his|its|it's|that's|every|any|time|where|who|which|by|into|people|somebody|someone)$",
);
final _accepts = _pattern(
  r"^(?:(?:oh|uh|um|and|yeah|mm-hmm),? )*(?:okay|ok|great|perfect|thank|thanks|sounds good|awesome|sure|got it|yes|yep|yeah|will do|absolutely|all right|alright|cool|please|no problem|of course|definitely|i will|i can|i'll|that works|that'd be|that would be|wonderful|excellent)\b",
);

/// Whether the sentences around number [i] walk through how something goes with anyone ("the customer
/// calls, I will review the form") or show it on the screen, not what somebody will do after this meeting.
bool _inProcedure(List<_Source> sources, int i) {
  for (var j = math.max(0, i - 2); j <= math.min(sources.length - 1, i + 2); j++) {
    if (sources[j].turn != sources[i].turn) continue;
    if (_anyone.hasMatch(sources[j].text) || (j - i).abs() < 2 && _clicking.hasMatch(sources[j].text)) return true;
  }
  return false;
}

final _clicking = _pattern(r"\b(?:click|clicking|scroll|drop-?down|hit (?:save|send|submit|enter|next))\b");

/// The task in a sentence, or null when it has none worth writing down. Precision first: talk about
/// the meeting itself, advice, stories and "what if" stay in the transcript.
_Task? _task(_Source source, _Talk talk) {
  final text = source.text.replaceAll(_noises, '');
  final item = _actionItem.firstMatch(text);
  if (item != null && _topicWords(text.substring(item.end)).length >= 2 && !text.endsWith('?')) {
    final line = _taskLine(text.substring(item.end));
    return _Task('', line, 9, due: dueDayIn(line, talk.meeting.started));
  }
  _Task? best;
  for (final match in talk.ask.allMatches(text)) {
    final task = _judge(source, text, talk, match);
    if (task != null && task.score > (best?.score ?? 0)) best = task;
  }
  return best;
}

const _enough = 4.3;

_Task? _judge(_Source source, String text, _Talk talk, RegExpMatch match) {
  final before = text.substring(0, match.start).trimRight();
  final lead = text.substring(match.start, match.end).toLowerCase();
  final mine = match.namedGroup('i') != null;
  final ours = match.namedGroup('we') != null;
  final who = match.namedGroup('who')?.toLowerCase();
  final verb = match.namedGroup('verb')!.toLowerCase();
  String? owner;
  if (who != null) {
    owner = talk.names[who];
    if (owner == null) return null;
  }
  if (_notNow.hasMatch(before) && !lead.startsWith('if you')) return null;
  if (_hypothetical.hasMatch(before) || _uncertain.hasMatch(before)) return null;

  final verbAt = match.end - verb.length;
  final line = _taskLine(text.substring(verbAt));
  final words = line.split(_whiteSpace);
  if (words.length < 3 || lead.split(' ').length + words.length < 5 || _speech.hasMatch(line)) return null;
  final object = line.length > verb.length ? line.substring(verb.length) : '';
  final things = [
    for (final word in _terms.allMatches(object))
      if (!_emptyTask.hasMatch(word[0]!) && !_stopWords.contains(word[0]!.toLowerCase())) word[0]!.toLowerCase(),
  ];
  if (things.isEmpty) return null;

  final request = !mine && !ours && who == null;
  if (request) {
    owner = _addressed(text, before, talk);
  }
  final question = text.endsWith('?');
  if (question && (mine || ours)) return null; // "What can I send you?"

  var score = _reaches.hasMatch(verb) ? 3.0 : 1.5;
  score += switch (lead.split(' $verb').first) {
    final l when l.startsWith("i'll") || l.startsWith('i will') => 2.2,
    final l when l.startsWith("i'm") || l.startsWith('i am') => 1.2,
    final l when l.startsWith('i can') || l.startsWith('i could') => .2,
    final l when l.startsWith('let me') => .2,
    _ when mine => 1.2,
    final l when l.startsWith("let's") => -.6,
    _ when ours => .9,
    _ when who != null => 1.8,
    final l when l.startsWith('can you') || l.startsWith('could you') || l.startsWith('will you') => 1.4,
    final l when l.startsWith('i need you') || l.startsWith('i want you') || l.startsWith("i'd like") => 2.0,
    final l when l.startsWith('please') || l.startsWith("don't forget") => 1.4,
    final l when l.startsWith('make sure') || l.startsWith('be sure') => .2,
    final l when l.startsWith('you can') || l.startsWith('you could') || l.startsWith('you ') => -1.2,
    _ => .2,
  };
  final subjects = things.where((word) => !_vague.contains(word)).toSet();
  score += math.min(subjects.length, 3) * .7;
  if (subjects.isEmpty) score -= 1.2;
  final person = things.any(talk.words.contains) || _namedSomeone.hasMatch(object);
  if (person) score += 1.2;
  // "... and then we publish it on Friday" says nothing about when this is due.
  final due = dueDayIn('$before $line', talk.meeting.started);
  if (due != null) score += 1.6;
  if (owner != null) score += 1;
  if (talk.end - source.start < talk.end * .15) score += .6;
  final reply = talk.replies(source, seconds: 12, most: 1)?.firstOrNull;
  if (reply != null && source.rest <= 6 && _accepts.hasMatch(reply)) score += request ? 1.4 : 1;

  if (_showing.hasMatch(text)) score -= 2.5;
  // "Let me give you a tour", "I'm about to open the box": happening while it is said.
  if (due == null && (lead.startsWith("i'm about to") || lead.startsWith('let me') && _tellsNow.hasMatch(verb))) score -= 1.5;
  // "When the guests come in, I'll share the menu": what always happens.
  if (due == null && _eachTime.hasMatch(before)) score -= 2.5;
  if (words.length <= 3 && due == null && !person && verb.startsWith('get ')) score -= .5;
  if (ours && due == null && _pattern(r'^(?:pay|buy|purchase)$').hasMatch(verb)) score -= 1.2;
  if (_general.hasMatch(text)) score -= 1.8;
  if (_conditional.hasMatch(object)) score -= 1.2;
  if (_past.hasMatch(text)) score -= 1.2;
  if (_anyone.hasMatch(line)) score -= 1.5;
  if (words.length > 24) score -= 1.2;
  if (before.split(_whiteSpace).length > 14) score -= .8;
  score -= .5 * _loose.allMatches(line).length.clamp(0, 4);
  return score < _enough ? null : _Task(verb, line, score, mine: mine, owner: owner, due: due);
}

// "I will meet with the student": how it goes with anyone, more often than a task.
final _anyone = _pattern(r"\b(?:a|any|every|each|the) (?:student|customer|client|patient|user|person|employee|parent)\b");
final _tellsNow = _pattern(r"^(?:give|tell|share|add|put|bring|get|pull|create|write|build|change|leave|print)\b");
final _eachTime = _pattern(r"\b(?:before|when|whenever|after|once|as soon as|every) (?:we|you|they|he|she|the|a|an|somebody|someone|people|students|time|day)\b");
final _past = _pattern(r"\b(?:yesterday|last (?:week|month|year|time|night)|already|years ago|months ago|weeks ago|earlier|had to)\b");
final _namedSomeone = RegExp(r"\b(?:to|with|for|ask|tell|call|email|let|remind|from|give|send|contact|and) (?:Mr\.?|Mrs\.?|Ms\.?|Miss|Dr\.?)?\s*[A-Z][a-z]{2,}\b");

/// "Riley, can you ..." or "can you ..., Riley?": the name when it is one of the meeting's.
String? _addressed(String text, String before, _Talk talk) {
  final first = RegExp(r"([A-Za-z]+)(?: ([A-Za-z]+))?,?$").firstMatch(before);
  final last = RegExp(r", ([A-Za-z]+)(?: ([A-Za-z]+))?[.?!]*$").firstMatch(text);
  for (final found in [first, last]) {
    if (found == null) continue;
    for (final said in [if (found[2] != null) '${found[1]} ${found[2]}', ?found[2], found[1]!]) {
      final name = talk.names[said.toLowerCase()];
      if (name != null) return name;
    }
  }
  return null;
}

// Where a promise stops and the talk goes on.
final _runsOn = _pattern(
  r"(?:[,;:—-]* (?:because|cause|but|until|say|so that|so (?:we|i|you|they|that|it|he|she|then|if|when)|and (?:then|so|what|who|how|when|where|i|we|you|they|he|she|it|that|this|if|just|see|say|make sure)|which|or (?:else|whatever|something|anything)|unless|since|you know|i mean|i think|i guess|if (?:you want|you need|you'd like|that's|possible|that)|i'll|i will|i can|please|we can|we could|you can|let me|let's|is that|does that|does it|sound good|would that|right\?|okay\?)\b|[;—]|, (?:right|okay|you know|uh|um|like|and|i|we|you|then|so|if|just|whatever|or|that|it|he|she|they|what|let|yeah|no|is|the|this|because|but)\b)",
);
final _trail = _pattern(
  r"(?:[, ]+(?:okay|right|please|you know|and|or|so|um|uh|as well|too|like|the|a|to|i|just|real quick|really quick|for sure|at least|or something|and stuff|and everything|if possible|but|with|is|then|actually|basically|though|of|for|that|until|about|from|on|at|what|when|where|how|kind of|kind))+$",
);

String _taskLine(String text) {
  var line = _tidyLine(text);
  // "Check, but ..." has nothing before the turn: it comes out too short to be a task.
  final stop = _runsOn.firstMatch(line);
  if (stop != null) line = line.substring(0, stop.start);
  line = line.replaceFirst(RegExp(r'[\s.,;:!?-]+$'), '').replaceFirst(_trail, '');
  return line.isEmpty ? line : line[0].toUpperCase() + line.substring(1);
}

final _noises = _pattern(r",? *\b(?:uh|um|uhm|er|you know|i mean)\b(?:,(?= )|(?=[ .!?]))");
final _stutter = _pattern(r"\b(\w+(?:'\w+)?(?: \w+(?:'\w+)?)?)(?:,? \1\b)+");
final _doubled = {'had', 'that', 'very', 'really', 'no'};

/// The sentence without its false start, noises and repeated words. Nothing is added or reordered.
String _tidyLine(String text) {
  var line = text.replaceAll(_whiteSpace, ' ').replaceAll(_noises, '');
  line = line.replaceAllMapped(_stutter, (m) => _doubled.contains(m[1]!.toLowerCase()) ? m[0]! : m[1]!);
  return _clean(line.trim());
}

const _weWill =
    r"^(?:let's|we're (?:all )?(?:going to|gonna)|we are (?:all )?going to|we'll|we will|i think we'll|i think we're going to|we're not (?:going to|gonna)|we are not going to|we won't) (?:just |probably |definitely |actually |still )*";
final _goWith = _pattern(
  '$_weWill(?:go with|go for|use|keep (?!\\w+ing\\b)|stick with|stop|switch|move (?:it|that|this|them|the|to|our|from)|drop|get rid of|replace|do away with|require|offer|adopt|leave (?:it|that|the)|allow|accept|hold off|combine|split|limit|skip|cancel|call (?:it|that|this|those|these|them)|change|have (?:a|an|one|two|three|four|no|only)|start (?!getting|thinking|talking|looking|going|with|from|over|here|by|off|to\\b)\\w+ing)\\b\\s*',
);
final _refuses = _pattern(r"^(?:we're not (?:going to|gonna)|we are not going to|we won't) (?!have|get|be|go|see|say|read|know|let|need|want|talk|worry|do (?:it|that|this))\w+\s+");
final _settledPlan = _pattern(
  r"^(?:the plan is(?: now)?(?: going)? (?:to|that|for)|our plan is to|the final (?:choice|answer) is|we(?:'ve| have)? (?:all )?(?:agreed|decided|settled|chose|opted) (?:to|on|that|against|not|for|this|the|it|we)|we(?:'re| are) (?:going with|sticking with|getting rid of|switching to|moving to)|(?:we've|it's been|it was) decided (?:to|on|that|against|not)|from now on|(?:going|moving) forward,? we(?:'re| are|'ll| will)|we(?:'ve| have)? (?:changed|renamed|switched|moved) (?:the|our|some|all|to|from)|we(?:'re| are) no longer (?=\w+ing\b)|we(?:'re| are) (?:always )?(?:going to|gonna)? ?(?:start|starting) on (?=(?:mon|tues|wednes|thurs|fri|satur|sun)days?\b))\b\s*",
);

/// How sure it is that the sentence settles something; 0 when it does not.
double _settles(String line) {
  if (line.endsWith('?') ||
      _showing.hasMatch(line) ||
      _conditional.hasMatch(line) ||
      _general.hasMatch(line) ||
      _uncertain.hasMatch(line) ||
      _passing.hasMatch(line)) {
    return 0;
  }
  final plan = _settledPlan.firstMatch(line);
  final match = plan ?? _refuses.firstMatch(line) ?? _goWith.firstMatch(line);
  if (match == null) return 0;
  final rest = line.substring(match.end);
  final about = [
    for (final word in _topicWords(rest))
      if (!_vague.contains(word.toLowerCase())) word,
  ];
  final length = line.split(_whiteSpace).length;
  if (about.length < (plan != null || _clearChoice.hasMatch(match[0]!) ? 1 : 2) || length < 4 || length > 32 || _discussing.hasMatch(rest)) return 0;
  final score = (plan != null ? 3 : 2) + math.min(about.length, 3) * .5 - .4 * _loose.allMatches(rest).length;
  return score < 2 ? 0 : score;
}

// A plan for today is not a choice, and a sentence that stops halfway says none.
final _passing = _pattern(r"\b(?:i guess|today|tonight|tomorrow|right now|this (?:morning|afternoon|evening)|in a (?:bit|minute|second)|(?:as|the|a|to|of|for|and|with)[.]?$)");
final _clearChoice = _pattern(r"\b(?:go with|use|keep|stick with|stop|switch|get rid of|replace|do away with|leave|adopt|cancel|drop|skip)(?: (?:it|that|the))?\s*$");

final _discussing = _pattern(
  r"^(?:(?:the|that|this|a|an|on|to|it|with|from) )*(?:next (?:one|slide|question|topic|thing|page|section)|example|going|moving|talking|question|discussion|conversation|meeting going|same)\b",
);

/// The line to show: what was said, without the false start. Null when the quote already reads well.
String? _brief(_Source source, MeetingNoteKind kind, List<_Source>? related, _Task? task) {
  if (kind == MeetingNoteKind.decision && _ratified.hasMatch(source.text) && related != null) {
    return _clean(related.first.text).replaceFirst(
      _pattern(r'^(?:we should|i suggest we|let\x27s) '),
      'Agreed to ',
    );
  }
  if (kind == MeetingNoteKind.deferred && related != null && related.first.text.endsWith('?')) {
    final question = _clean(related.first.text)
        .replaceAll(_pattern(r"\b(?:like|uh|um) +"), '')
        .replaceFirst(_pattern(r'^can this .*can this '), 'Can this ');
    if (_pattern(r'not make a decision (?:right now|today)').hasMatch(source.text) && !_date.hasMatch(source.text)) {
      return 'Revisit later — $question';
    }
    return '$question ${_clean(source.text)}';
  }
  final text = task?.line ?? _tidyLine(source.text);
  return text == source.text ? null : text;
}

/// Statements keep their own source. Additional timestamps point to the
/// proposal, question or earlier promise. An empty list marks a folded line.
Map<_Source, List<_Source>> _resolveOutcomes(
  List<_Source> sources,
  Map<_Source, MeetingNoteKind> kinds,
  Map<_Source, _Task> tasks,
) {
  final links = <_Source, List<_Source>>{};
  final questions = <_Source, Set<String>>{};
  final actions = <_Source, Set<String>>{};
  _Source? previous;
  _Source? recentQuestion;
  for (final source in sources) {
    final last = previous;
    previous = source;
    final text = source.text;
    final kind = kinds[source]!;
    final near =
        last != null &&
        source.start >= last.start &&
        source.start - last.start <= 45;
    if (near &&
        _ratified.hasMatch(text) &&
        kinds[last] == MeetingNoteKind.recommendation &&
        !_conditional.hasMatch(last.text) &&
        !last.text.endsWith('?')) {
      links[source] = [last];
      links[last] = [];
      continue;
    }
    if (kind == MeetingNoteKind.question) {
      recentQuestion = source;
      if (_isOpen(text)) {
        questions[source] = _subjects(text);
      }
      continue;
    }
    final question = recentQuestion;
    if (kind == MeetingNoteKind.deferred &&
        question != null &&
        source.start - question.start <= 35 &&
        _pattern(r'\b(?:that|this|it)\b').hasMatch(text)) {
      // Follow a short restatement back to the specific original request.
      final topics = _subjects(question.text);
      final earlier = sources
          .where(
            (q) =>
                q.text.endsWith('?') &&
                q.start <= question.start &&
                q != question &&
                question.start - q.start <= 25 &&
                _subjects(q.text).length > topics.length &&
                _subjects(q.text).intersection(topics).isNotEmpty,
          )
          .lastOrNull;
      final context = [?earlier, question];
      links[source] = context;
      for (final q in context) {
        links[q] = [];
        questions.remove(q);
      }
      recentQuestion = null;
    }
    if (kind == MeetingNoteKind.action ||
        kind == MeetingNoteKind.decision ||
        kind == MeetingNoteKind.deferred ||
        (kind == MeetingNoteKind.overview &&
            _resolved.hasMatch(text) &&
            !_conditional.hasMatch(text) &&
            !_uncertain.hasMatch(text))) {
      final terms = _subjects(text);
      for (final q in questions.keys.toList()) {
        final subject = questions[q]!;
        if (subject.isEmpty ||
            terms.intersection(subject).length <
                (subject.length == 1 ? 1 : 2)) {
          continue;
        }
        final opening = _clean(q.text).toLowerCase();
        if (opening.startsWith('who') &&
            !_pattern(r'\b(responsible|assigned|handle|deliver)\b')
                .hasMatch(text) &&
            !(kind == MeetingNoteKind.action &&
                source.speaker != null &&
                _topicWords(q.text)
                    .map((w) => w.toLowerCase())
                    .any(
                      (w) =>
                          _doable.hasMatch(w) &&
                          text.toLowerCase().contains(w),
                    ))) {
          continue;
        }
        if (opening.startsWith('when') && !_date.hasMatch(text)) continue;
        if (opening.startsWith('why') &&
            !text.toLowerCase().contains('because')) {
          continue;
        }
        if (kind == MeetingNoteKind.action &&
            !opening.startsWith('who') &&
            !opening.startsWith('when')) {
          continue;
        }
        if (recentQuestion == q) recentQuestion = null;
        links[q] = [];
        (links[source] ??= []).add(q);
        questions.remove(q);
      }
      if (kind != MeetingNoteKind.action) continue;
      for (final prior in actions.keys.toList()) {
        // "Can you send it?" and "I'll send it" are one follow-up: the promise.
        final promised =
            tasks[source]!.mine &&
            !tasks[prior]!.mine &&
            source.voice != prior.voice &&
            source.start - prior.start < 60;
        final verb = tasks[source]!.verb, earlierVerb = tasks[prior]!.verb;
        final due = tasks[source]!.due;
        final sameDay = verb == earlierVerb && due != null && due == tasks[prior]!.due;
        // Two people naming the next meeting mean the same one.
        final sameMeeting = sameDay && verb.startsWith('meet') && !tasks[source]!.mine && !tasks[prior]!.mine;
        if (!promised &&
            !sameMeeting &&
            (source.voice != prior.voice || source.speaker != prior.speaker)) {
          continue;
        }
        if (verb != earlierVerb && !(_hands.hasMatch(verb) && _hands.hasMatch(earlierVerb))) {
          continue;
        }
        final earlier = actions[prior]!;
        if (!promised && tasks[prior]!.mine != tasks[source]!.mine) {
          continue;
        }
        // A repeated delivery can refer back to "it" after naming the draft.
        // Distinct addressees or opposite commitments must stay separate.
        final recipients = _pattern(r"\b(?:to|for) ([a-z]+)\b");
        final firstRecipient = recipients.firstMatch(prior.text)?[1];
        final nextRecipient = recipients.firstMatch(text)?[1];
        if (firstRecipient != null &&
            nextRecipient != null &&
            firstRecipient != nextRecipient) {
          continue;
        }
        if (!sameDay && (terms.isEmpty ||
            terms.intersection(earlier).length < 2 ||
            terms.intersection(earlier).length * 2 <
                (terms.length < earlier.length
                    ? terms.length
                    : earlier.length))) {
          continue;
        }
        final oldDate = _date.firstMatch(prior.text)?[0]?.toLowerCase();
        final newDate = _date.firstMatch(text)?[0]?.toLowerCase();
        if (oldDate != null && newDate != null && oldDate != newDate) continue;
        final keep = oldDate != null && newDate == null ? prior : source;
        final drop = keep == source ? prior : source;
        (links[keep] ??= []).addAll([drop, ...?links[drop]]);
        links[drop] = [];
        actions.remove(drop);
        break;
      }
      if (links[source]?.isEmpty != true) actions[source] = terms;
    }
  }
  return links;
}

final _unknown = _pattern(
  r"\b(?:i don't know|i'm not (?:sure|certain)|not sure (?:yet|about|if|what|how|who|when|where)|no idea|(?:have|need) to (?:find out|figure (?:that|it) out|ask)|(?:let me|i'll|we'll|i can) (?:ask(?! you)|find out|double check)|haven't (?:heard|decided|figured)|still waiting|to be determined|don't have an answer)\b",
);
final _answered = _pattern(r"^(?:(?:uh|um|oh|well),? )*(?:yes|yep|no|nope|correct|exactly|right)\b");
final _asksWell = _pattern(
  r"^(?:who|what|where|when|why|which|how|can|could|do|does|did|is|are|should|will|would|has|have|if|once|at what|for the|in the)\b",
);
final _smallTalk = _pattern(
  r"\b(?:right|okay|huh|correct|you know|make sense|makes sense|hear me|see my|see that|see this|how are you|how's it going|what's up|does that|is that|is this|do you see|did you say|you mean|remember|what do you think|what is that|what's that|who's that|see it|my screen)\??$|\b(?:can you (?:hear|see)|do you (?:see|remember|want|have)|what if|why don't|why not|how about|what about|how do you feel|how are you|you guys (?:feel|think)|how come|would you say|are you talking|you were)\b",
);
final _pointing = _pattern(r"\b(?:it|that|this|these|those|they|he|she|them|him|her|there|here|you|your)\b");

/// At most five specific questions nobody answered, spread over the meeting.
List<_Source> _openQuestions(List<_Source> asked, _Talk talk) {
  final open = <(_Source, double)>[];
  for (final source in asked) {
    final text = source.text;
    final stated = _question.hasMatch(text);
    final words = text.split(_whiteSpace).length;
    final replies = talk.replies(source);
    final reply = replies?.join(' ') ?? '';
    final first = replies?.where((text) => text.split(_whiteSpace).length > 2).firstOrNull ?? '';
    final nobodyKnew = _unknown.hasMatch(first.length > 160 ? first.substring(0, 160) : first);
    if (!_isOpen(text) && !(nobodyKnew && words > 5 && _asksWell.hasMatch(_clean(text)))) continue;
    if (!stated && (words > 30 || _smallTalk.hasMatch(text))) continue;
    final about = source.terms.where((word) => !_vague.contains(word)).length;
    if (about < (nobodyKnew ? 2 : 1)) continue;
    var score = 1.0 + math.min(about, 4) * .5 - .4 * _pointing.allMatches(text).length;
    if (stated) score += 2;
    if (replies != null && !stated) {
      // The same person going on, or an answer from someone else, closes it, unless they say they do not know.
      if (source.rest > 12 || _answered.hasMatch(reply)) continue;
      if (nobodyKnew) {
        score += 3;
      } else if (reply.split(_whiteSpace).length > 3 || talk.goesOn(source)) {
        continue;
      }
    }
    if (score < (replies == null ? 1.2 : 1.6)) continue;
    // Asked again later: one line.
    final same = open.indexWhere((other) {
      final shared = source.terms.intersection(other.$1.terms).length;
      return shared >= 2 && shared * 3 > 2 * math.min(source.terms.length, other.$1.terms.length);
    });
    if (same < 0) {
      open.add((source, score));
    } else if (score > open[same].$2) {
      open[same] = (source, score);
    }
  }
  open.sort((a, b) {
    final order = b.$2.compareTo(a.$2);
    return order != 0 ? order : a.$1.start.compareTo(b.$1.start);
  });
  return [for (final (source, _) in open.take(5)) source];
}
