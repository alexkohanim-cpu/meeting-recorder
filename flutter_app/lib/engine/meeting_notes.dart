import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'library.dart';
import 'meeting_metadata.dart';

enum MeetingNotesTemplate {
  general('General'),
  checkIn('Check-in'),
  troubleshooting('Troubleshooting'),
  training('Training');

  const MeetingNotesTemplate(this.label);
  final String label;
}

enum MeetingNoteKind {
  overview('Overview'),
  decision('Possible decisions'),
  action('Suggested follow-ups'),
  question('Open questions'),
  progress('Progress'),
  blocker('Blockers'),
  symptom('Symptoms'),
  attemptedFix('Things tried'),
  takeaway('Takeaways');

  const MeetingNoteKind(this.label);
  final String label;
}

const _notesKey = 'recorderNotes';

class MeetingNoteExcerpt {
  const MeetingNoteExcerpt({
    required this.id,
    required this.kind,
    required this.sourceText,
    required this.start,
    this.speaker,
    this.editedText,
    this.approved = false,
    this.hasSource = true,
  });

  final String id;
  final MeetingNoteKind kind;
  final String sourceText;
  final double start;
  final String? speaker;
  final String? editedText;
  final bool approved;

  /// A reviewed note can outlive its passage after retranscription.
  final bool hasSource;

  String get text => editedText ?? sourceText;

  MeetingNoteExcerpt copyWith({
    String? editedText,
    bool? approved,
    bool? hasSource,
  }) => MeetingNoteExcerpt(
    id: id,
    kind: kind,
    sourceText: sourceText,
    start: start,
    speaker: speaker,
    editedText: editedText ?? this.editedText,
    approved: approved ?? this.approved,
    hasSource: hasSource ?? this.hasSource,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.name,
    'sourceText': sourceText,
    'start': start,
    if (speaker != null) 'speaker': speaker,
    if (editedText != null) 'editedText': editedText,
    if (approved) 'approved': true,
    if (!hasSource) 'hasSource': false,
  };

  factory MeetingNoteExcerpt.fromJson(Map<String, dynamic> json) =>
      MeetingNoteExcerpt(
        id: json['id'] as String,
        kind: MeetingNoteKind.values.byName(json['kind'] as String),
        sourceText: json['sourceText'] as String,
        start: (json['start'] as num).toDouble(),
        speaker: json['speaker'] as String?,
        editedText: json['editedText'] as String?,
        approved: json['approved'] == true,
        hasSource: json['hasSource'] != false,
      );
}

class MeetingNotes {
  const MeetingNotes({
    required this.sourceDigest,
    required this.template,
    required this.excerpts,
    this.suggestedTitle,
    this.personalNotes = '',
  });

  final String sourceDigest;
  final MeetingNotesTemplate template;
  final List<MeetingNoteExcerpt> excerpts;
  final String? suggestedTitle;
  final String personalNotes;

  bool isStale(Meeting meeting) =>
      sourceDigest != meetingNotesSourceDigest(meeting);

  MeetingNotes copyWith({
    List<MeetingNoteExcerpt>? excerpts,
    String? personalNotes,
  }) => MeetingNotes(
    sourceDigest: sourceDigest,
    template: template,
    suggestedTitle: suggestedTitle,
    excerpts: excerpts ?? this.excerpts,
    personalNotes: personalNotes ?? this.personalNotes,
  );

  Map<String, Object?> toJson() => {
    'version': 1,
    'sourceDigest': sourceDigest,
    'template': template.name,
    'excerpts': [for (final excerpt in excerpts) excerpt.toJson()],
    if (suggestedTitle != null) 'suggestedTitle': suggestedTitle,
    if (personalNotes.isNotEmpty) 'personalNotes': personalNotes,
  };

  factory MeetingNotes.fromJson(Map<String, dynamic> json) {
    if (json['version'] != 1) {
      throw const FormatException('Unsupported notes format.');
    }
    return MeetingNotes(
      sourceDigest: json['sourceDigest'] as String,
      template: MeetingNotesTemplate.values.byName(json['template'] as String),
      excerpts: [
        for (final excerpt in json['excerpts'] as List)
          MeetingNoteExcerpt.fromJson(excerpt as Map<String, dynamic>),
      ],
      suggestedTitle: json['suggestedTitle'] as String?,
      personalNotes: json['personalNotes'] as String? ?? '',
    );
  }
}

MeetingNotes? readMeetingNotes(Meeting meeting) {
  try {
    final data = readMeetingMetadata(meeting.folder)[_notesKey];
    return data == null
        ? null
        : MeetingNotes.fromJson(data as Map<String, dynamic>);
  } catch (_) {
    return null;
  }
}

void saveMeetingNotes(Meeting meeting, MeetingNotes notes) {
  final existing = readMeetingMetadata(meeting.folder)[_notesKey];
  // Preserve notes from a newer client, or originals we could not decode.
  if (existing != null) MeetingNotes.fromJson(existing as Map<String, dynamic>);
  writeMeetingMetadataValue(meeting.folder, _notesKey, notes.toJson());
}

String _digest(Object? parts) =>
    sha256.convert(utf8.encode(jsonEncode(parts))).toString();

String meetingNotesSourceDigest(Meeting meeting) => _digest([
  for (final turn in meeting.turns)
    [
      turn['start'],
      turn['end'],
      turn['text'],
      turn['spk'],
      if (turn['spk'] case final num speaker)
        [
          meeting.names['${speaker.toInt()}'],
          meeting.guessed.containsKey('${speaker.toInt()}'),
          if (meeting.automatic.contains('${speaker.toInt()}')) 'automatic',
        ],
    ],
]);

typedef _Source = ({double start, String text, String? speaker});

final _sentence = RegExp(r'\S.*?(?:[.!?]+(?=\s|$)|$)', dotAll: true);
final _whiteSpace = RegExp(r'\s+');
final _terms = RegExp(r"[A-Za-z][A-Za-z0-9'-]*");
final _stopWords =
    '''
a about actually after all also am and any are as at back basically be because been before being both
but by can could did do does doing down each either else even every few first for from get go going
good got had has have having he her here hey him his how i if in into is it it's its just know last
let let's like look lot made make many may me meeting might most much my need next no nor not now of
off okay on one only or other our out over please really right said same say see she should so some
still sure take talk tell than that that's the their them then there these they thing things think
this those through time to today too two under up us use very want was way we we're well were what
when where whether which who why will with would yeah yes you your um uh decided agreed decision
gonna wanna gotta kinda sorta
mean guess maybe pretty probably kind
stuff something anything everything somebody someone everybody people guys bit little
more getting done put come coming went saying talking yep yeah
okay alright fine cool great sorry thanks thank again around off another different whatever
able bigger enough exactly
sometimes happen happens happening needs trying try wanted wants says three four five six weeks days years
'''
        .split(_whiteSpace)
        .toSet();

List<String> _topicWords(String text) => [
  for (final match in _terms.allMatches(text))
    if (match[0]!.length >= 3 &&
        !match[0]!.contains("'") &&
        !_stopWords.contains(match[0]!.toLowerCase()))
      match[0]!,
];

Iterable<_Source> _sources(Meeting meeting) sync* {
  final words = meeting.passageWords();
  for (var i = 0; i < meeting.turns.length; i++) {
    final turn = meeting.turns[i];
    final text = turn['text'];
    final start = turn['start'];
    final speaker = turn['spk'];
    if (text is! String || start is! num || !start.isFinite || start < 0) {
      continue;
    }
    final key = speaker is num ? '${speaker.toInt()}' : null;
    final name =
        key == null ||
            (meeting.guessed.containsKey(key) &&
                !meeting.automatic.contains(key))
        ? null
        : meeting.names[key];
    final passageWords = i < words.length
        ? words[i]
        : const <Map<String, dynamic>>[];
    final wordMatches = RegExp(r'\S+').allMatches(text).toList();
    var wordIndex = 0;
    for (final sentence in _sentence.allMatches(text)) {
      final quote = sentence[0]!.trim();
      if (_topicWords(quote).isEmpty || quote.length > 450) continue;
      while (wordIndex + 1 < wordMatches.length &&
          wordMatches[wordIndex].end <= sentence.start) {
        wordIndex++;
      }
      final word = wordIndex < passageWords.length
          ? passageWords[wordIndex]
          : null;
      final at = word?['t'];
      final hasTiming =
          at is num &&
          at.isFinite &&
          at >= start &&
          (wordMatches[wordIndex][0] == word?['w']);
      yield (
        start: hasTiming ? at.toDouble() : start.toDouble(),
        text: quote,
        speaker: name,
      );
    }
  }
}

final _decision = RegExp(
  r"\b(?:(?:we|the (?:team|board|group)) (?:agreed to|decided to|approved)|the decision (?:is|was) to|motion (?:passed|carried))\b",
  caseSensitive: false,
);
final _question = RegExp(
  r'\b(?:open question|still need to (?:decide|confirm|determine)|remains unclear)\b',
  caseSensitive: false,
);
final _action = RegExp(
  r"\b(?:(?:I|we)(?:'ll| will) (?:send|check|confirm|follow up|schedule|review|share|prepare|write|contact|bring|update|test|submit)|action item)\b",
  caseSensitive: false,
);
final _progress = RegExp(
  r'\b(?:completed|finished|shipped|resolved|rolled out|is now working)\b',
  caseSensitive: false,
);
final _blocker = RegExp(
  r"\b(?:blocked|waiting (?:for|on)|pending|can't proceed|cannot proceed)\b",
  caseSensitive: false,
);
final _symptom = RegExp(
  r"\b(?:fails?|failed|failing|errors?|broken|crash(?:es|ed)?|doesn't work)\b",
  caseSensitive: false,
);
final _attempt = RegExp(
  r'\b(?:tried|restarted|replaced|tested|checked|attempted)\b',
  caseSensitive: false,
);
final _takeaway = RegExp(
  r'\b(?:remember|make sure|a useful rule|always|never|the lesson|practice)\b',
  caseSensitive: false,
);
final _conditional = RegExp(
  r'\b(?:if|suppose|imagine|maybe|unless|hypothetically)\b',
  caseSensitive: false,
);

MeetingNoteKind _kind(String text, MeetingNotesTemplate template) {
  if (text.endsWith('?') || _question.hasMatch(text)) {
    return MeetingNoteKind.question;
  }
  if (_conditional.hasMatch(text)) return MeetingNoteKind.overview;
  if (_decision.hasMatch(text)) return MeetingNoteKind.decision;
  if (_action.hasMatch(text)) return MeetingNoteKind.action;
  return switch (template) {
    MeetingNotesTemplate.checkIn when _blocker.hasMatch(text) =>
      MeetingNoteKind.blocker,
    MeetingNotesTemplate.checkIn when _progress.hasMatch(text) =>
      MeetingNoteKind.progress,
    MeetingNotesTemplate.troubleshooting when _attempt.hasMatch(text) =>
      MeetingNoteKind.attemptedFix,
    MeetingNotesTemplate.troubleshooting when _symptom.hasMatch(text) =>
      MeetingNoteKind.symptom,
    MeetingNotesTemplate.training when _takeaway.hasMatch(text) =>
      MeetingNoteKind.takeaway,
    _ => MeetingNoteKind.overview,
  };
}

final _explicitTopic = RegExp(
  r"^(?:(?:our|the|today's) (?:main )?topic (?:is|was)|we're here to discuss|we are here to discuss)\s+([^.!?]{5,74})[.!?]*$",
  caseSensitive: false,
);

String _displayTitle(String value) =>
    value[0].toUpperCase() + value.substring(1);

String? _title(
  List<_Source> sources,
  Map<String, int> frequency,
  Set<String> recurring,
) {
  if (sources.isEmpty) return null;
  final start = sources.first.start;
  final span = sources.last.start - start;
  final useCoverage = span >= 60;
  int section(_Source source) => useCoverage
      ? (((source.start - start) / span) * 4).floor().clamp(0, 3)
      : 0;

  for (final source in sources) {
    final topic = _explicitTopic.firstMatch(source.text)?[1]?.trim();
    if (topic == null) continue;
    final terms = _topicWords(topic).map((word) => word.toLowerCase()).toSet();
    if (terms.length < 2) continue;
    if (!useCoverage) return _displayTitle(topic);
    final supportingSections = {
      for (final other in sources)
        if (other != source &&
            terms
                    .intersection(
                      _topicWords(other.text)
                          .map((word) => word.toLowerCase())
                          .toSet(),
                    )
                    .length >=
                (terms.length < 4 ? 2 : (terms.length + 1) ~/ 2))
          section(other),
    };
    if (supportingSections.length >= 2) return _displayTitle(topic);
  }

  // Count a phrase once per passage and prefer evidence spread across the recording.
  final phrases = <String, ({String label, int mentions, Set<int> sections})>{};
  final sentences = <String>{};
  for (final source in sources) {
    if (!sentences.add(source.text.toLowerCase())) continue;
    final words = _terms.allMatches(source.text).toList();
    final counted = <String>{};
    for (var i = 1; i < words.length; i++) {
      final first = words[i - 1][0]!, second = words[i][0]!;
      final a = first.toLowerCase(), b = second.toLowerCase();
      if ((frequency[a] ?? 0) < 2 || (frequency[b] ?? 0) < 2 || a == b) {
        continue;
      }
      if (source.text
          .substring(words[i - 1].end, words[i].start)
          .trim()
          .isNotEmpty) {
        continue;
      }
      final key = '$a $b';
      if (!counted.add(key)) continue;
      final old = phrases[key];
      final sections = old?.sections ?? <int>{};
      sections.add(section(source));
      phrases[key] = (
        label: old?.label ?? '$first $second',
        mentions: (old?.mentions ?? 0) + 1,
        sections: sections,
      );
    }
  }
  recurring.addAll(
    phrases.entries.where((e) => e.value.mentions >= 2).map((e) => e.key),
  );
  final ranked =
      phrases.entries.where((entry) {
        final evidence = entry.value;
        return evidence.mentions >= 2 &&
            (!useCoverage || evidence.sections.any((part) => part > 0));
      }).toList()..sort((a, b) {
        final coverage = b.value.sections.length.compareTo(
          a.value.sections.length,
        );
        if (coverage != 0) return coverage;
        final count = b.value.mentions.compareTo(a.value.mentions);
        return count != 0 ? count : a.key.compareTo(b.key);
      });
  if (ranked.isEmpty) return null;
  final first = ranked.first;
  final title = _displayTitle(first.value.label);
  if (sources.length >= 50) {
    final used = first.key.split(' ').toSet();
    for (final other in ranked.skip(1)) {
      if (other.value.mentions >= 3 &&
          !other.key.split(' ').any(used.contains)) {
        return '$title · ${_displayTitle(other.value.label)}';
      }
    }
  }
  return title;
}

MeetingNotes generateMeetingNotes(
  Meeting meeting, {
  MeetingNotesTemplate template = MeetingNotesTemplate.general,
  MeetingNotes? previous,
}) {
  final sources = _sources(meeting).toList();
  final excerpts = <MeetingNoteExcerpt>[];
  final overview = <_Source>[];
  final questions = <_Source>[];
  final frequency = <String, int>{};
  final seen = <(MeetingNoteKind, String)>{};
  final kinds = <MeetingNoteKind, int>{};
  final prior = {
    for (final entry in previous?.excerpts ?? <MeetingNoteExcerpt>[])
      entry.id: entry,
  };

  void addExcerpt(MeetingNoteKind kind, _Source source) {
    final excerptId = _digest([source.start.toStringAsFixed(3), source.text]);
    final reviewed = prior.remove(excerptId);
    // A previously confirmed action outranks a changed heuristic.
    if (reviewed?.approved == true) kind = MeetingNoteKind.action;
    excerpts.add(
      MeetingNoteExcerpt(
        id: excerptId,
        kind: kind,
        sourceText: source.text,
        start: source.start,
        speaker: source.speaker,
        editedText: reviewed?.editedText,
        approved: kind == MeetingNoteKind.action && reviewed?.approved == true,
      ),
    );
  }

  for (final source in sources) {
    final kind = _kind(source.text, template);
    if (!seen.add((kind, source.text.toLowerCase()))) continue;
    for (final word in _topicWords(
      source.text,
    ).map((w) => w.toLowerCase()).toSet()) {
      frequency.update(word, (n) => n + 1, ifAbsent: () => 1);
    }
    if (kind == MeetingNoteKind.question) {
      if (_question.hasMatch(source.text) ||
          (_topicWords(source.text).length >= 2 &&
              source.text.split(_whiteSpace).length >= 5)) {
        questions.add(source);
      }
      continue;
    }
    if (kind == MeetingNoteKind.overview) {
      overview.add(source);
      continue;
    }
    final count = kinds[kind] ?? 0;
    if (count >= 12) continue;
    kinds[kind] = count + 1;
    addExcerpt(kind, source);
  }

  final phrases = <String>{};
  final title = _title(sources, frequency, phrases);
  final outcome = RegExp(
    r"\b(?:the (?:problem|issue|challenge|goal|risk|plan|solution|recommendation)|we (?:need|should|have) to|we (?:should|could)|the reason|in order to|recommend|responsible for|the next step)\b",
    caseSensitive: false,
  );
  final filler = RegExp(
    r"^(?:so|and|but|yeah|okay|uh|um|i mean|it|that|they|then)\b",
    caseSensitive: false,
  );
  // Rank distinct sentences across the recording. Keep exact words and seek
  // times, but favor concise, informative passages over long lists of terms.
  void select(List<_Source> pool, MeetingNoteKind kind, int sections) {
    if (pool.isEmpty) return;
    final used = <String>{};
    final span = pool.last.start - pool.first.start;
    final buckets = List.generate(sections, (_) => <_Source>[]);
    for (var i = 0; i < pool.length; i++) {
      final offset = span > 0
          ? (pool[i].start - pool.first.start) / span
          : i / pool.length;
      buckets[(offset * sections).floor().clamp(0, sections - 1)].add(pool[i]);
    }
    double? lastStart;
    for (final bucket in buckets) {
      _Source? best;
      var bestScore = 0.0;
      for (final candidate in bucket) {
        final text = candidate.text;
        final unique = _topicWords(text).map((w) => w.toLowerCase()).toSet();
        if (unique.length < 2 && !_question.hasMatch(text)) continue;
        if (kind == MeetingNoteKind.overview &&
            pool.length > 6 &&
            text.split(_whiteSpace).length < 5) {
          continue;
        }
        if (used.containsAll(unique)) continue;
        final relevance = unique.fold<double>(
          0,
          (sum, word) =>
              sum +
              (frequency[word] ?? 0).clamp(0, 6) *
                  (used.contains(word) ? .25 : 1),
        );
        final words = _terms
            .allMatches(text.toLowerCase())
            .map((m) => m[0]!)
            .toList();
        var recurring = false;
        for (var i = 1; i < words.length; i++) {
          if (phrases.contains('${words[i - 1]} ${words[i]}')) {
            recurring = true;
            break;
          }
        }
        final priority =
            outcome.hasMatch(text) ||
            _blocker.hasMatch(text) ||
            _question.hasMatch(text) ||
            _symptom.hasMatch(text) ||
            _progress.hasMatch(text);
        final score =
            (lastStart != null &&
                    candidate.start - lastStart < span / (sections * 3)
                ? .35
                : 1) *
            (priority ? 2.4 : 1) *
            (recurring ? 1.55 : 1) *
            (filler.hasMatch(text) ? .65 : 1) *
            relevance /
            (unique.length + 3 + (text.length - 145).clamp(0, 450) / 12);
        if (score > bestScore) {
          best = candidate;
          bestScore = score;
        }
      }
      if (best != null) {
        lastStart = best.start;
        addExcerpt(kind, best);
        used.addAll(_topicWords(best.text).map((w) => w.toLowerCase()));
      }
    }
  }

  select(overview, MeetingNoteKind.overview, overview.length > 90 ? 6 : 3);
  select(questions, MeetingNoteKind.question, 4);

  // Keep reviewed lines when reprocessing invalidates their exact timestamp or source quote.
  excerpts.addAll(
    prior.values
        .where((entry) => entry.editedText != null || entry.approved)
        .map((entry) => entry.copyWith(hasSource: false)),
  );
  excerpts.sort((a, b) {
    final section = a.kind.index.compareTo(b.kind.index);
    return section != 0 ? section : a.start.compareTo(b.start);
  });
  return MeetingNotes(
    sourceDigest: meetingNotesSourceDigest(meeting),
    template: template,
    suggestedTitle: title,
    excerpts: excerpts,
    personalNotes: previous?.personalNotes ?? '',
  );
}

String exportMeetingNotes(Meeting meeting, MeetingNotes notes) {
  final lines = <String>['# ${meeting.title}', ''];
  if (notes.isStale(meeting)) {
    lines.addAll(['Transcript changed since these notes were generated.', '']);
  }
  for (final kind in MeetingNoteKind.values) {
    final entries = notes.excerpts
        .where((excerpt) => excerpt.kind == kind)
        .toList();
    if (entries.isEmpty) continue;
    lines.add('## ${kind.label}');
    for (final excerpt in entries) {
      final source = excerpt.hasSource
          ? clock(excerpt.start)
          : 'source changed';
      lines.add('- [$source] ${excerpt.text}');
    }
    lines.add('');
  }
  if (notes.personalNotes.trim().isNotEmpty) {
    lines.addAll(['## My notes', notes.personalNotes.trim(), '']);
  }
  return lines.join('\n');
}
