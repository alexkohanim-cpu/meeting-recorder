import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'library.dart';
import 'meeting_metadata.dart';

export 'summary_export.dart';

part 'recap_outcomes.dart';

enum MeetingNotesTemplate {
  general('General'),
  checkIn('Check-in'),
  troubleshooting('Troubleshooting'),
  training('Training');

  const MeetingNotesTemplate(this.label);
  final String label;
}

enum MeetingNoteKind {
  decision('Decisions'),
  action('Follow-ups'),
  deferred('Put off for later'),
  recommendation('Recommendations'),
  overview('Key points'),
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

/// Raise this when the quick summary gets better: meetings written by an earlier one are written again
/// when they are opened, keeping every hand edit.
const quickSummaryRevision = 2;
const _keep = Object();

class MeetingNoteExcerpt {
  const MeetingNoteExcerpt({
    required this.id,
    required this.kind,
    required this.sourceText,
    required this.start,
    this.speaker,
    this.editedText,
    this.summary,
    this.relatedStarts = const [],
    this.approved = false,
    this.hasSource = true,
    this.owner,
    this.due,
    this.added = false,
    this.removed = false,
  });

  final String id;
  final MeetingNoteKind kind;
  final String sourceText;
  final double start;
  final String? speaker;
  final String? editedText;
  final String? summary;
  final List<double> relatedStarts;
  final bool approved;

  /// A reviewed note can outlive its passage after retranscription.
  final bool hasSource;

  /// Who does it: a confirmed speaker's own promise, or the name someone typed.
  final String? owner;

  /// The day it is due (no time of day).
  final DateTime? due;

  /// Typed by hand, or picked from the transcript: not something the app found.
  final bool added;

  /// Taken off the summary by hand. Kept, so writing the summary again does not bring it back.
  final bool removed;

  String get text => editedText ?? summary ?? sourceText;

  /// Someone changed, tracked, added or removed this line: writing the summary again keeps it.
  bool get touched => editedText != null || approved || added || removed;

  /// [owner] and [due] take null to clear them; leave them out to keep what is there.
  MeetingNoteExcerpt copyWith({
    MeetingNoteKind? kind,
    String? editedText,
    bool? approved,
    bool? hasSource,
    bool? removed,
    Object? owner = _keep,
    Object? due = _keep,
  }) => MeetingNoteExcerpt(
    id: id,
    kind: kind ?? this.kind,
    sourceText: sourceText,
    start: start,
    speaker: speaker,
    editedText: editedText ?? this.editedText,
    summary: summary,
    relatedStarts: relatedStarts,
    approved: approved ?? this.approved,
    hasSource: hasSource ?? this.hasSource,
    owner: identical(owner, _keep) ? this.owner : owner as String?,
    due: identical(due, _keep) ? this.due : due as DateTime?,
    added: added,
    removed: removed ?? this.removed,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    // Keep v1 readers able to open new categories as general notes.
    if (kind == MeetingNoteKind.deferred ||
        kind == MeetingNoteKind.recommendation) ...{
      'kind': 'overview',
      'outcome': kind.name,
    } else
      'kind': kind.name,
    if (summary != null) 'summary': summary,
    if (relatedStarts.isNotEmpty) 'relatedStarts': relatedStarts,
    'sourceText': sourceText,
    'start': start,
    if (speaker != null) 'speaker': speaker,
    if (editedText != null) 'editedText': editedText,
    if (approved) 'approved': true,
    if (!hasSource) 'hasSource': false,
    if (owner != null) 'owner': owner,
    if (due != null) 'due': isoDay(due!),
    if (added) 'added': true,
    if (removed) 'removed': true,
  };

  factory MeetingNoteExcerpt.fromJson(Map<String, dynamic> json) =>
      MeetingNoteExcerpt(
        id: json['id'] as String,
        kind: _kindNamed(json['outcome'] ?? json['kind']),
        summary: json['summary'] as String?,
        relatedStarts: [
          for (final n in (json['relatedStarts'] as List? ?? []))
            (n as num).toDouble(),
        ],
        sourceText: json['sourceText'] as String,
        start: (json['start'] as num).toDouble(),
        speaker: json['speaker'] as String?,
        editedText: json['editedText'] as String?,
        approved: json['approved'] == true,
        hasSource: json['hasSource'] != false,
        owner: json['owner'] is String ? json['owner'] as String : null,
        due: json['due'] is String ? parseDay(json['due'] as String) : null,
        added: json['added'] == true,
        removed: json['removed'] == true,
      );
}

/// A category a newer version added reads as a general note instead of losing the whole summary.
MeetingNoteKind _kindNamed(Object? name) =>
    MeetingNoteKind.values.where((kind) => kind.name == name).firstOrNull ??
    MeetingNoteKind.overview;

/// 2026-12-23: how a due day is stored.
String isoDay(DateTime day) =>
    '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';

DateTime? parseDay(String value) {
  final parts = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
  if (parts == null) return null;
  final day = DateTime(
    int.parse(parts[1]!),
    int.parse(parts[2]!),
    int.parse(parts[3]!),
  );
  return isoDay(day) == value ? day : null;
}

/// One part of the meeting: what it was about and where it starts.
class MeetingTopic {
  const MeetingTopic({required this.title, required this.start, this.summary});

  final String title;
  final double start;
  final String? summary;

  Map<String, Object?> toJson() => {
    'title': title,
    'start': start,
    if (summary != null) 'summary': summary,
  };

  static MeetingTopic? fromJson(Object? json) {
    if (json is! Map || json['title'] is! String || json['start'] is! num) {
      return null;
    }
    final start = (json['start'] as num).toDouble();
    if (!start.isFinite || start < 0) return null;
    return MeetingTopic(
      title: json['title'] as String,
      start: start,
      summary: json['summary'] is String ? json['summary'] as String : null,
    );
  }
}

class MeetingNotes {
  const MeetingNotes({
    required this.sourceDigest,
    required this.template,
    required this.excerpts,
    this.suggestedTitle,
    this.personalNotes = '',
    this.overview,
    this.topics = const [],
    this.model,
    this.revision = 1,
  });

  final String sourceDigest;
  final MeetingNotesTemplate template;
  final List<MeetingNoteExcerpt> excerpts;
  final String? suggestedTitle;
  final String personalNotes;

  /// Two or three sentences on what the meeting was for and what came of it (a language model only).
  final String? overview;

  /// The meeting's parts in order, to see what was covered and jump there.
  final List<MeetingTopic> topics;

  /// The local language model that wrote this; null for the app's own quick summary.
  final String? model;

  /// Which [quickSummaryRevision] wrote this.
  final int revision;

  /// What the summary shows: everything except lines someone removed.
  Iterable<MeetingNoteExcerpt> get shown =>
      excerpts.where((entry) => !entry.removed);

  Iterable<MeetingNoteExcerpt> ofKind(MeetingNoteKind kind) =>
      shown.where((entry) => entry.kind == kind);

  /// Show a single outcome, its context and the next commitment first.
  /// Keep the actual excerpts so playback and edits always target the original.
  List<MeetingNoteExcerpt> get highlights {
    MeetingNoteExcerpt? first(MeetingNoteKind kind) =>
        shown.where((e) => e.hasSource && e.kind == kind).firstOrNull;
    final result = <MeetingNoteExcerpt>[];
    final outcome =
        first(MeetingNoteKind.decision) ??
        first(MeetingNoteKind.deferred) ??
        first(MeetingNoteKind.progress) ??
        first(MeetingNoteKind.recommendation);
    if (outcome != null) result.add(outcome);
    final reason =
        first(MeetingNoteKind.blocker) ??
        shown
            .where(
              (e) =>
                  e.hasSource &&
                  e.kind == MeetingNoteKind.overview &&
                  _rationale.hasMatch(e.text),
            )
            .firstOrNull;
    if (reason != null) result.add(reason);
    final action = first(MeetingNoteKind.action);
    if (action != null) result.add(action);
    return result;
  }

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
    overview: overview,
    topics: topics,
    model: model,
    revision: revision,
  );

  Map<String, Object?> toJson() => {
    'version': 1,
    'sourceDigest': sourceDigest,
    'template': template.name,
    'excerpts': [for (final excerpt in excerpts) excerpt.toJson()],
    if (suggestedTitle != null) 'suggestedTitle': suggestedTitle,
    if (personalNotes.isNotEmpty) 'personalNotes': personalNotes,
    if (overview != null) 'overview': overview,
    if (topics.isNotEmpty)
      'topics': [for (final topic in topics) topic.toJson()],
    if (model != null) 'model': model,
    if (revision != 1) 'revision': revision,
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
      overview: json['overview'] is String ? json['overview'] as String : null,
      topics: [
        for (final topic in json['topics'] is List ? json['topics'] as List : const [])
          ?MeetingTopic.fromJson(topic),
      ],
      model: json['model'] is String ? json['model'] as String : null,
      revision: json['revision'] is int ? json['revision'] as int : 1,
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

class RecapChanged implements Exception {}

void saveMeetingNotes(
  Meeting meeting,
  MeetingNotes notes, {
  bool checkPrevious = false,
  MeetingNotes? previous,
}) {
  editMeetingMetadata(meeting.folder, (metadata, save) {
    final existing = metadata[_notesKey];
    // Preserve notes from a newer client, or originals we could not decode.
    final saved = existing == null
        ? null
        : MeetingNotes.fromJson(existing as Map<String, dynamic>);
    if (checkPrevious &&
        jsonEncode(saved?.toJson()) != jsonEncode(previous?.toJson())) {
      throw RecapChanged();
    }
    _store(metadata, meeting, notes);
    save();
  });
}

void _store(Map<String, dynamic> metadata, Meeting meeting, MeetingNotes notes) {
  metadata[_notesKey] = notes.toJson();
  if (notes.isStale(meeting)) return;
  final title = notes.suggestedTitle?.trim();
  if (title == null || title.isEmpty) {
    metadata.remove('recapTitle');
  } else {
    metadata['recapTitle'] = title;
  }
}

/// Save a newly written summary over the old one in one locked step, so a hand edit is kept even
/// when it was made while the new one was being written.
MeetingNotes putMeetingNotes(Meeting meeting, MeetingNotes written) =>
    editMeetingMetadata(meeting.folder, (metadata, save) {
      final existing = metadata[_notesKey];
      final notes = keepEdits(
        written,
        existing == null
            ? null
            : MeetingNotes.fromJson(existing as Map<String, dynamic>),
        meeting,
      );
      _store(metadata, meeting, notes);
      save();
      return notes;
    });

String _digest(Object? parts) =>
    sha256.convert(utf8.encode(jsonEncode(parts))).toString();

/// The id of a line taken from the transcript: the same passage always gets the same one.
String noteId(double start, String sourceText) =>
    _digest([start.toStringAsFixed(3), sourceText]);

/// Read, change and save the notes in one locked step, so an edit made on another screen (or by
/// another copy of the app) in between is kept. [change] returns null to leave them alone.
MeetingNotes? editMeetingNotes(
  Meeting meeting,
  MeetingNotes? Function(MeetingNotes? current) change,
) => editMeetingMetadata(meeting.folder, (metadata, save) {
  final existing = metadata[_notesKey];
  final updated = change(
    existing == null
        ? null
        : MeetingNotes.fromJson(existing as Map<String, dynamic>),
  );
  if (updated == null) return null;
  metadata[_notesKey] = updated.toJson();
  save();
  return updated;
});

/// [fresh] with everything someone did to the summary [before] it was written again: their wording,
/// ticks, owners, due days, added lines, their own notes, and the lines they removed. A new line about
/// the same passage does not come back next to the one they corrected or removed.
MeetingNotes keepEdits(MeetingNotes fresh, MeetingNotes? before, Meeting meeting) {
  if (before == null) return fresh;
  final same = before.sourceDigest == fresh.sourceDigest;
  final edited = [
    for (final line in before.excerpts)
      if (line.touched)
        same || line.added && !line.hasSource
            ? line
            : line.copyWith(hasSource: _stillSaid(meeting, line)),
  ];
  bool covered(MeetingNoteExcerpt line) => edited.any(
    (e) =>
        e.id == line.id ||
        line.hasSource &&
            e.hasSource &&
            (e.kind == line.kind || e.removed) &&
            (e.start == line.start ||
                e.relatedStarts.contains(line.start) ||
                line.relatedStarts.contains(e.start)) &&
            (e.sourceText.contains(line.sourceText) ||
                line.sourceText.contains(e.sourceText)),
  );
  final excerpts = [
    ...edited,
    for (final line in fresh.excerpts)
      if (!covered(line)) line,
  ]..sort(_inOrder);
  return fresh.copyWith(excerpts: excerpts, personalNotes: before.personalNotes);
}

int _inOrder(MeetingNoteExcerpt a, MeetingNoteExcerpt b) {
  final section = a.kind.index.compareTo(b.kind.index);
  if (section != 0) return section;
  // Lines typed by hand have no time of their own: they follow what was said.
  if (a.hasSource != b.hasSource && (a.added || b.added)) {
    return a.added && !a.hasSource ? 1 : -1;
  }
  return a.start.compareTo(b.start);
}

/// Whether the transcript still has [line]'s words where they were said.
bool _stillSaid(Meeting meeting, MeetingNoteExcerpt line) {
  String plain(String text) => text.replaceAll(_whiteSpace, ' ').trim();
  final said = plain(line.sourceText.split('\n').first);
  if (said.isEmpty) return false;
  for (final turn in meeting.turns.reversed) {
    if ((turn['start'] as num) > line.start + .05) continue;
    return plain('${turn['text']}').contains(said);
  }
  return false;
}

/// Change one line of the summary. Throws a StateError when it is not there any more.
MeetingNotes updateMeetingNote(
  Meeting meeting,
  String id,
  MeetingNoteExcerpt Function(MeetingNoteExcerpt line) update,
) => editMeetingNotes(meeting, (current) {
  if (current == null || !current.excerpts.any((entry) => entry.id == id)) {
    throw StateError('This line changed. Open the meeting again to see the current summary.');
  }
  return current.copyWith(
    excerpts: [
      for (final entry in current.excerpts)
        entry.id == id ? update(entry) : entry,
    ],
  );
})!;

/// Put a line on the summary by hand: typed, or picked from the transcript, when [start] and
/// [sourceText] say where it was said. A passage that is already listed is kept, not repeated.
MeetingNotes addMeetingNote(
  Meeting meeting, {
  required MeetingNoteKind kind,
  required String text,
  double? start,
  String? sourceText,
  String? speaker,
  String? owner,
  DateTime? due,
}) => editMeetingNotes(meeting, (current) {
  final notes = current ?? generateMeetingNotes(meeting);
  final line = text.trim();
  if (line.isEmpty) throw const FormatException('Type something first.');
  final said = sourceText?.trim() ?? '';
  final fromTranscript = start != null && said.isNotEmpty;
  final id = fromTranscript
      ? noteId(start, said)
      : 'added-${_digest([DateTime.now().microsecondsSinceEpoch, notes.excerpts.length, line])}';
  final entry = MeetingNoteExcerpt(
    id: id,
    kind: kind,
    sourceText: fromTranscript ? said : line,
    start: fromTranscript ? start : 0,
    speaker: speaker,
    editedText: fromTranscript && line != said ? line : null,
    approved: kind == MeetingNoteKind.action,
    hasSource: fromTranscript,
    owner: owner,
    due: due,
    added: true,
  );
  return notes.copyWith(
    excerpts: [
      for (final other in notes.excerpts)
        if (other.id != id) other,
      entry,
    ],
  );
})!;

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

typedef _Source = ({double start, String text, String? speaker, String? voice});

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
      if ((_topicWords(quote).isEmpty && !_ratified.hasMatch(quote)) ||
          quote.length > 450) {
        continue;
      }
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
        voice: key,
      );
    }
  }
}

final _decision = RegExp(
  r"\b(?:(?:we|the (?:team|board|group)) (?:agreed (?:to|on|that)|decided (?:to|on|that|against)|settled on|voted to|chose to|approved|rejected|adopted)|the decision (?:is|was) to|motion (?:passed|carried)|the (?:proposal|motion|request) was (?:approved|rejected))\b",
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
  if (_conditional.hasMatch(text) || _uncertain.hasMatch(text)) {
    return MeetingNoteKind.overview;
  }
  if (_deferred.hasMatch(text)) return MeetingNoteKind.deferred;
  if (_recommendation.hasMatch(text)) return MeetingNoteKind.recommendation;
  final informal = _informalDecision.firstMatch(text);
  if (informal != null &&
      _topicWords(text.substring(informal.end)).isNotEmpty) {
    return MeetingNoteKind.decision;
  }
  final decision = _decision.firstMatch(text);
  if (decision != null &&
      (decision[0]!.startsWith('motion ') ||
          decision[0]!.contains(' was ') ||
          _topicWords(text.substring(decision.end)).isNotEmpty)) {
    return MeetingNoteKind.decision;
  }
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
  r"^(?:(?:our|the|today's) (?:main )?topic (?:is|was)|we(?:'re| are) here to (?:discuss|review)|today we(?:'ll| will) (?:discuss|review|cover)|today's (?:meeting|discussion) is about|the focus (?:today|of this meeting) is)\s+([^.!?]{5,74})[.!?]*$",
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
  const filler = {
    'makes sense',
    'make sense',
    'moving forward',
    'super easy',
    'per second',
    'long term',
    'right here',
    'sounds good',
    'doesn’t matter',
    'little bit',
    'real quick',
    'last week',
    'next week',
  };
  final sentences = <String>{};
  for (final source in sources) {
    if (!sentences.add(source.text.toLowerCase())) continue;
    final words = _terms.allMatches(source.text).toList();
    final counted = <String>{};
    // Keep a repeated three-word subject intact when it has as much
    // support as its parts (e.g. "winter travel budget", not "travel budget").
    for (var i = 0; i < words.length; i++) {
      final terms = <String>[];
      for (var j = i; j < words.length && j < i + 3; j++) {
        final word = words[j][0]!;
        final keyWord = word.toLowerCase();
        if ((frequency[keyWord] ?? 0) < 2 || terms.contains(keyWord)) break;
        if (j > i &&
            source.text
                .substring(words[j - 1].end, words[j].start)
                .trim()
                .isNotEmpty) {
          break;
        }
        if (terms.isNotEmpty && filler.contains('${terms.last} $keyWord')) {
          break;
        }
        terms.add(keyWord);
        if (terms.length < 2) continue;
        final key = terms.join(' ');
        if (!counted.add(key)) continue;
        final old = phrases[key];
        final sections = old?.sections ?? <int>{};
        sections.add(section(source));
        phrases[key] = (
          label:
              old?.label ??
              source.text
                  .substring(words[i].start, words[j].end)
                  .replaceAll(_whiteSpace, ' '),
          mentions: (old?.mentions ?? 0) + 1,
          sections: sections,
        );
      }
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
        if (count != 0) return count;
        final length = b.key
            .split(' ')
            .length
            .compareTo(a.key.split(' ').length);
        return length != 0 ? length : a.key.compareTo(b.key);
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
  final links = _resolveOutcomes(sources, template);
  final excerpts = <MeetingNoteExcerpt>[];
  final overview = <_Source>[];
  final questions = <_Source>[];
  final frequency = <String, int>{};
  final seen = <(MeetingNoteKind, String)>{};
  final kinds = <MeetingNoteKind, int>{};

  void addExcerpt(MeetingNoteKind kind, _Source source) => excerpts.add(
    MeetingNoteExcerpt(
      id: noteId(source.start, source.text),
      kind: kind,
      sourceText: source.text,
      start: source.start,
      speaker: source.speaker,
      summary: _brief(source, kind, links[source]),
      relatedStarts: {
        for (final item in links[source] ?? const <_Source>[])
          if (item.start != source.start) item.start,
      }.toList(),
    ),
  );

  for (final source in sources) {
    final kind =
        _ratified.hasMatch(source.text) && links[source]?.isNotEmpty == true
        ? MeetingNoteKind.decision
        : _kind(source.text, template);
    if (links[source]?.isEmpty == true) continue;
    if (!seen.add((
      kind,
      kind == MeetingNoteKind.action
          ? '${source.voice}:${source.speaker}:${source.text.toLowerCase()}'
          : source.text.toLowerCase(),
    ))) {
      continue;
    }
    for (final word in _topicWords(
      source.text,
    ).map((w) => w.toLowerCase()).toSet()) {
      frequency.update(word, (n) => n + 1, ifAbsent: () => 1);
    }
    if (kind == MeetingNoteKind.question) {
      if (_isOpen(source.text)) {
        questions.add(source);
      }
      continue;
    }
    if (kind == MeetingNoteKind.overview) {
      if (links[source]?.isNotEmpty == true) {
        addExcerpt(kind, source);
        continue;
      }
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
    r"\b(?:the (?:problem|issue|challenge|goal|risk|plan|solution|recommendation)|we (?:need|have) to|the reason|because|in order to|responsible for|the next step)\b",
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
            (_rationale.hasMatch(text) && text.length < 200 ? 4 : 1) *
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

  select(overview, MeetingNoteKind.overview, excerpts.isEmpty ? 3 : 2);
  select(questions, MeetingNoteKind.question, 3);

  excerpts.sort(_inOrder);
  return keepEdits(
    MeetingNotes(
      sourceDigest: meetingNotesSourceDigest(meeting),
      template: template,
      suggestedTitle: title,
      excerpts: excerpts,
      revision: quickSummaryRevision,
    ),
    previous,
    meeting,
  );
}

/// The line under a meeting in the list: its first highlight. A transcript edit can make a stored
/// decision obsolete, so only highlights tied to the current text count.
String? recapPreview(Meeting meeting) {
  if (meeting.working != null || meeting.turns.isEmpty) return null;
  final notes = readMeetingNotes(meeting);
  final highlight = notes?.highlights.firstOrNull;
  if (highlight == null || notes!.isStale(meeting)) return null;
  return highlight.text.replaceAll(RegExp(r'\s+'), ' ').trim();
}
