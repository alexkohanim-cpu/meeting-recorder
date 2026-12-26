import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import 'due_days.dart';
import 'library.dart';
import 'meeting_metadata.dart';
import 'title_hint.dart';

export 'summary_export.dart';

part 'follow_up_person.dart';
part 'meeting_outline.dart';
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

/// What versions 0.3 and 0.4 leave out when they save a summary. They carry over a key of meeting.json
/// they do not know, but nothing they do not know inside the summary, so it is kept beside it as well.
const _besideKey = 'recorderNotesBeside';
const _newInSummary = ['overview', 'short', 'topics', 'voices', 'model', 'revision'];
const _newInLine = ['outcome', 'summary', 'relatedStarts', 'owner', 'due', 'added', 'removed']; // the first three: since 0.4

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

  /// Who does it, as saved: a confirmed speaker's own promise, or the name someone typed; empty when
  /// someone took the name off. Voices are named later: ask [FollowUpPeople] who has it now.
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

  /// [speaker], [owner] and [due] take null to clear them; leave them out to keep what is there.
  MeetingNoteExcerpt copyWith({
    MeetingNoteKind? kind,
    String? sourceText,
    double? start,
    String? editedText,
    String? summary,
    bool? approved,
    bool? hasSource,
    bool? removed,
    Object? speaker = _keep,
    Object? owner = _keep,
    Object? due = _keep,
  }) => MeetingNoteExcerpt(
    id: id,
    kind: kind ?? this.kind,
    sourceText: sourceText ?? this.sourceText,
    start: start ?? this.start,
    speaker: identical(speaker, _keep) ? this.speaker : speaker as String?,
    editedText: editedText ?? this.editedText,
    summary: summary ?? this.summary,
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

/// A voice nobody had named when the summary was written.
final unnamedVoice = RegExp(r'\bSpeaker (\d{1,3})\b');

class MeetingNotes {
  const MeetingNotes({
    required this.sourceDigest,
    required this.template,
    required this.excerpts,
    this.suggestedTitle,
    this.personalNotes = '',
    this.overview,
    this.short,
    this.topics = const [],
    this.voices = const {},
    this.model,
    this.revision = 1,
    this.known = const {},
  });

  final String sourceDigest;
  final MeetingNotesTemplate template;
  final List<MeetingNoteExcerpt> excerpts;
  final String? suggestedTitle;
  final String personalNotes;

  /// What happened, told in a few short paragraphs: who met and what for, what came of it, who does
  /// what and what is still open (a language model only).
  final String? overview;

  /// The same in one line, for the list of meetings.
  final String? short;

  /// The meeting's parts in order, to see what was covered and jump there.
  final List<MeetingTopic> topics;

  /// The voices without a name that the text calls "Speaker 2": by that number, which voice of the
  /// transcript it was and a moment it speaks. [named] puts in the name somebody gave since.
  final Map<int, ({int spk, double at})> voices;

  /// The local language model that wrote this; null for the app's own quick summary.
  final String? model;

  /// Which [quickSummaryRevision] wrote this.
  final int revision;

  /// Lines whose owner and day this version saved before, also when there were none. Not saved itself.
  final Set<String> known;

  /// What the summary shows: everything except lines someone removed.
  Iterable<MeetingNoteExcerpt> get shown =>
      excerpts.where((entry) => !entry.removed);

  Iterable<MeetingNoteExcerpt> ofKind(MeetingNoteKind kind) =>
      shown.where((entry) => entry.kind == kind);

  /// What a language model lists as takeaways are mistakes that somebody corrected.
  String heading(MeetingNoteKind kind) =>
      kind == MeetingNoteKind.takeaway && model != null ? 'Mistakes caught' : kind.label;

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
    Map<int, ({int spk, double at})>? voices,
  }) => MeetingNotes(
    sourceDigest: sourceDigest,
    template: template,
    suggestedTitle: suggestedTitle,
    excerpts: excerpts ?? this.excerpts,
    personalNotes: personalNotes ?? this.personalNotes,
    overview: overview,
    short: short,
    topics: topics,
    voices: voices ?? this.voices,
    model: model,
    revision: revision,
    known: known,
  );

  /// As it is shown: "Speaker 2 will call" says "Sam Park will call" as soon as that voice has a sure
  /// name, without writing the summary again, and "Speaker 3 will call" when it is the third voice now.
  /// Not for saving: a name can still be corrected.
  MeetingNotes named(Meeting meeting) {
    if (voices.isEmpty) return this;
    final called = <String, String>{}, unnamed = <int, ({int spk, double at})>{};
    for (final MapEntry(key: number, value: voice) in voices.entries) {
      final (:spk, :at) = voice;
      // That moment is somebody else's now, or the voices are new: then nobody knows who was meant.
      if (!meeting.turns.any((t) => t['spk'] == spk && (t['start'] as num) <= at && at <= (t['end'] as num? ?? at))) continue;
      final name = meeting.sureName(spk), now = meeting.speakerOrder.indexOf(spk) + 1;
      if (name == null) unnamed[now] = voice;
      called['Speaker $number'] = name ?? 'Speaker $now';
    }
    String? fill(String? text) => text?.replaceAllMapped(unnamedVoice, (m) => called[m[0]] ?? m[0]!);
    return MeetingNotes(
      sourceDigest: sourceDigest,
      template: template,
      suggestedTitle: suggestedTitle,
      excerpts: [for (final e in excerpts) e.summary == null ? e : e.copyWith(summary: fill(e.summary), owner: fill(e.owner))],
      personalNotes: personalNotes,
      overview: fill(overview),
      short: fill(short),
      topics: [for (final t in topics) MeetingTopic(title: fill(t.title)!, start: t.start, summary: fill(t.summary))],
      voices: unnamed,
      model: model,
      revision: revision,
      known: known,
    );
  }

  Map<String, Object?> toJson() => {
    'version': 1,
    'sourceDigest': sourceDigest,
    'template': template.name,
    'excerpts': [for (final excerpt in excerpts) excerpt.toJson()],
    if (suggestedTitle != null) 'suggestedTitle': suggestedTitle,
    if (personalNotes.isNotEmpty) 'personalNotes': personalNotes,
    if (overview != null) 'overview': overview,
    if (short != null) 'short': short,
    if (topics.isNotEmpty)
      'topics': [for (final topic in topics) topic.toJson()],
    if (voices.isNotEmpty)
      'voices': {for (final MapEntry(:key, :value) in voices.entries) '$key': [value.spk, value.at]},
    if (model != null) 'model': model,
    if (revision != 1) 'revision': revision,
  };

  factory MeetingNotes.fromJson(Map<String, dynamic> json, {Set<String> known = const {}}) {
    if (json['version'] != 1) {
      throw const FormatException('Unsupported notes format.');
    }
    final excerpts = [
      for (final excerpt in json['excerpts'] as List)
        MeetingNoteExcerpt.fromJson(excerpt as Map<String, dynamic>),
    ];
    // Version 0.4 does not say that a language model wrote the lines, but the model's have other ids.
    final byModel = json['revision'] == null &&
        excerpts.any((e) => !e.touched && !e.id.startsWith('added-') && e.id != noteId(e.start, e.sourceText));
    return MeetingNotes(
      sourceDigest: json['sourceDigest'] as String,
      template: MeetingNotesTemplate.values.byName(json['template'] as String),
      excerpts: excerpts,
      suggestedTitle: json['suggestedTitle'] as String?,
      personalNotes: json['personalNotes'] as String? ?? '',
      overview: json['overview'] is String ? json['overview'] as String : null,
      short: json['short'] is String ? json['short'] as String : null,
      topics: [
        for (final topic in json['topics'] is List ? json['topics'] as List : const [])
          ?MeetingTopic.fromJson(topic),
      ],
      voices: {
        if (json['voices'] case final Map all)
          for (final MapEntry(:key, :value) in all.entries)
            if ((int.tryParse('$key'), value) case (final int number, [final int spk, final num at])) number: (spk: spk, at: at.toDouble()),
      },
      model: json['model'] is String ? json['model'] as String : (byModel ? 'a language model' : null),
      revision: json['revision'] is int ? json['revision'] as int : 1,
      known: known,
    );
  }
}

MeetingNotes? readMeetingNotes(Meeting meeting) {
  try {
    return notesIn(readMeetingMetadata(meeting.folder));
  } catch (_) {
    return null;
  }
}

/// The summary in a meeting's [metadata], with what an older version of the app left out of it put back.
/// Throws when this version cannot read it.
MeetingNotes? notesIn(Map<String, dynamic> metadata) {
  final data = metadata[_notesKey] as Map<String, dynamic>?;
  if (data == null) return null;
  final beside = metadata[_besideKey];
  if (data['version'] != 1 || beside is! Map || beside['version'] != 1 || beside['lines'] is! List) {
    return MeetingNotes.fromJson(data);
  }
  final lines = {
    for (final line in beside['lines'] as List)
      if (line is Map<String, dynamic> && line['id'] is String) line['id'] as String: line,
  };
  final here = <Object?>{};
  Map<String, dynamic> whole(Map<String, dynamic> line) {
    here.add(line['id']);
    final ours = lines[line['id']];
    if (ours == null) return line;
    // Someone who edits or keeps a line in the older version, which still shows it, wants it back.
    final wanted = ours['removed'] == true &&
        (line['editedText'] != ours['editedText'] || line['approved'] == true && ours['approved'] != true);
    return {
      ...line,
      for (final key in _newInLine)
        if (ours.containsKey(key) && !line.containsKey(key) && !(wanted && key == 'removed')) key: ours[key],
    };
  }

  final same = beside['summary'] == _summaryId(data);
  return MeetingNotes.fromJson({
    ...data,
    if (same)
      for (final key in _newInSummary)
        if (beside.containsKey(key)) key: beside[key],
    'excerpts': [
      for (final line in data['excerpts'] as List) whole(line as Map<String, dynamic>),
      // A removed line the older version did not list again: still removed when the summary is written here.
      for (final line in lines.values)
        if (line['removed'] == true && !here.contains(line['id'])) line,
    ],
  }, known: lines.keys.toSet());
}

/// Tells a summary an older version only edited from one it wrote again.
String _summaryId(Map<String, dynamic> notes) => _digest([
  notes['sourceDigest'],
  notes['template'],
  notes['suggestedTitle'],
  for (final line in notes['excerpts'] as List)
    [(line as Map)['id'], line['kind']],
]);

/// The same summary always gives the same bytes: two devices that write it agree.
void _write(Map<String, dynamic> metadata, MeetingNotes notes) {
  final data = notes.toJson();
  metadata[_notesKey] = data;
  metadata[_besideKey] = {
    'version': 1,
    'summary': _summaryId(data),
    for (final key in _newInSummary)
      if (data.containsKey(key)) key: data[key],
    'lines': [
      for (final line in notes.excerpts)
        if (line.toJson() case final all when line.touched || _newInLine.any(all.containsKey))
          {
            for (final MapEntry(:key, :value) in all.entries)
              if (line.removed || key == 'id' || _newInLine.contains(key)) key: value,
          },
    ],
  };
}

class RecapChanged implements Exception {}

void saveMeetingNotes(
  Meeting meeting,
  MeetingNotes notes, {
  bool checkPrevious = false,
  MeetingNotes? previous,
}) {
  editMeetingMetadata(meeting.folder, (metadata, save) {
    // Preserve notes from a newer client, or originals we could not decode.
    final saved = notesIn(metadata);
    if (checkPrevious &&
        jsonEncode(saved?.toJson()) != jsonEncode(previous?.toJson())) {
      throw RecapChanged();
    }
    _store(metadata, meeting, notes);
    save();
  });
}

void _store(Map<String, dynamic> metadata, Meeting meeting, MeetingNotes notes) {
  _write(metadata, notes);
  if (notes.isStale(meeting)) return;
  _putTitle(metadata, notes);
}

void _putTitle(Map<String, dynamic> metadata, MeetingNotes notes) {
  final title = titleWith(
    metadata[titleHintKey],
    notes.suggestedTitle,
    topics: [for (final topic in notes.topics) (topic.start, topic.title)],
    written: notes.model != null,
  );
  if (title == null) {
    metadata.remove('recapTitle');
  } else {
    metadata['recapTitle'] = title;
  }
}

/// Put the app's title together again after [titleHintKey] changed; the summary stays as it is.
void refreshSuggestedTitle(Map<String, dynamic> metadata) {
  if (notesIn(metadata) case final notes?) _putTitle(metadata, notes);
}

/// The app can write [meeting]'s summary by itself: there is none, or a quick one from an earlier
/// version of the app or an earlier transcript. One a language model wrote is replaced only on request.
bool needsQuickSummary(Meeting meeting, MeetingNotes? notes) =>
    meeting.turns.isNotEmpty &&
    (notes == null ||
        notes.model == null && (notes.revision < quickSummaryRevision || notes.isStale(meeting)));

/// Save a newly written summary over the old one in one locked step, so a hand edit is kept even
/// when it was made while the new one was being written. [automatic] when nobody asked for it: meeting
/// sync then prefers what another device changed. One in place of a language model's was asked for.
MeetingNotes putMeetingNotes(Meeting meeting, MeetingNotes written, {bool automatic = false}) =>
    editMeetingMetadata(meeting.folder, (metadata, save) {
      final before = notesIn(metadata), notes = keepEdits(written, before, meeting);
      _store(metadata, meeting, notes);
      automatic && before?.model == null ? saveAutomaticSummary(meeting.folder, save) : save();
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
  final updated = change(notesIn(metadata));
  if (updated == null) return null;
  _write(metadata, updated);
  save();
  return updated;
});

/// [fresh] with everything someone did to the summary [before] it was written again: their wording,
/// ticks, owners, due days, added lines, their own notes, and the lines they removed. A new line about
/// the same passage does not come back next to the one they corrected or removed.
MeetingNotes keepEdits(MeetingNotes fresh, MeetingNotes? previous, Meeting meeting) {
  if (previous == null) return fresh;
  final before = previous.named(meeting); // its "Speaker 2" may be the third voice now
  final same = before.sourceDigest == fresh.sourceDigest;
  // Version 0.4 knew no owners or due days: a follow-up tracked there gets the ones found now.
  final older = before.model == null && before.revision == 1;
  MeetingNoteExcerpt known(MeetingNoteExcerpt line) {
    if (!older || before.known.contains(line.id)) return line; // without one here: someone cleared it
    if (line.editedText != null || line.owner != null || line.due != null) return line;
    final found = fresh.excerpts.where((e) => e.id == line.id).firstOrNull;
    return found == null ? line : line.copyWith(owner: found.owner, due: found.due);
  }

  late final said = _everythingSaid(meeting);
  MeetingNoteExcerpt found(MeetingNoteExcerpt line) {
    if (!_stillSaid(meeting, line)) {
      return _saidNow(said, line, before, fresh) ?? line.copyWith(hasSource: false);
    }
    // Its time can be a little off in a transcript made again: it is the line listed there now.
    double away(MeetingNoteExcerpt e) => (e.start - line.start).abs();
    final again = [
      for (final e in fresh.excerpts)
        if (e.sourceText == line.sourceText && away(e) <= _nearby) e,
    ]..sort((a, b) => away(a).compareTo(away(b)));
    return line.copyWith(hasSource: true, start: again.firstOrNull?.start);
  }

  final edited = [
    for (final line in before.excerpts.map(known))
      if (line.touched) same || line.added && !line.hasSource ? line : found(line),
  ];
  // The sentences those lines are about, also when the summary now has one under another heading.
  final sentences = {for (final e in edited) if (e.hasSource) noteId(e.start, e.sourceText)};
  bool covered(MeetingNoteExcerpt line) => sentences.contains(line.id) || edited.any(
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
  return fresh.copyWith(
    excerpts: excerpts,
    personalNotes: before.personalNotes,
    voices: {...before.voices, ...fresh.voices},
  );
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

/// How many seconds apart the same sentence can be in two transcripts of one meeting.
const _nearby = 5.0;

typedef _Said = ({double start, String text, String? speaker});

/// Every sentence, and every whole passage: a line picked from the transcript can be one.
List<_Said> _everythingSaid(Meeting meeting) {
  final sources = _sources(meeting).toList();
  final who = {for (final source in sources) source.turn: source.speaker};
  return [
    for (final source in sources) (start: source.start, text: source.text, speaker: source.speaker),
    for (final (i, turn) in meeting.turns.indexed)
      if (turn['start'] case final num start)
        (start: start.toDouble(), text: '${turn['text']}'.trim(), speaker: who[i]),
  ];
}

/// [line] with its sentence as it reads now: a word corrected in its place, or, in a transcript made
/// again or with a second recording, a word more or less and a slightly different time. Null when
/// something else was said there, or when it could be more than one sentence. The line keeps its id, so
/// a tick stays with it.
MeetingNoteExcerpt? _saidNow(List<_Said> said, MeetingNoteExcerpt line, MeetingNotes before, MeetingNotes fresh) {
  final [first, ...more] = line.sourceText.split('\n'); // a language model can cite several sentences
  final then = _plainWords(first);
  if (then.isEmpty) return null;
  double away(double start) => (start - line.start).abs();
  int? changed(_Said now) {
    if (away(now.start) > _nearby) return null;
    final words = _plainWords(now.text);
    if (away(now.start) <= .05 && words.length == then.length) {
      final other = words.indexed.where((e) => e.$2 != then[e.$1]).length;
      return other * 2 <= words.length ? other : null;
    }
    final other = _wordsApart(then, words);
    if (other == null || other == 0) return other;
    // A name nobody has any more was corrected since: the same voice, by its right name.
    final someoneElse =
        line.speaker != null &&
        now.speaker != null &&
        line.speaker != now.speaker &&
        said.any((e) => e.speaker == line.speaker);
    return someoneElse ? null : other;
  }

  var fewest = then.length;
  var found = <_Said>[];
  for (final now in said) {
    final other = changed(now);
    if (other == null || other > fewest) continue;
    // Another line of the summary is about that sentence: it was there before, next to this one.
    if (other > 0 &&
        before.excerpts.any((e) => e.id != line.id && e.sourceText == now.text && (e.start - now.start).abs() <= _nearby)) {
      continue;
    }
    if (other < fewest) found = [];
    fewest = other;
    found.add(now);
  }
  // Without word times several sentences share a start.
  if (found.isEmpty || fewest > 0 && found.map((e) => e.text).toSet().length > 1) return null;
  final now = found.reduce((a, b) => away(b.start) < away(a.start) ? b : a);
  final text = [now.text, ...more].join('\n');
  final again = fresh.excerpts.where((e) => e.start == now.start && e.sourceText == text).firstOrNull;
  return line.copyWith(
    hasSource: true,
    start: now.start,
    sourceText: text,
    summary: again?.summary,
    editedText: line.editedText == line.sourceText ? text : null, // added as it was said
  );
}

final _notInWords = RegExp(r"[^\p{L}\p{N}']+", unicode: true);
List<String> _plainWords(String text) => [
  for (final word in text.toLowerCase().replaceAll('’', "'").split(_whiteSpace))
    if (word.replaceAll(_notInWords, '') case final plain when plain.isNotEmpty) plain,
];

final _changesMeaning = RegExp(r"^(?:no|not|never|none|nor|neither|without|cannot|.*n't)$|\d");

/// How many words the longer of two sentences has more, when it is the shorter one otherwise. Null for
/// two different sentences: another word in place of one, several more, or one that turns it around.
int? _wordsApart(List<String> a, List<String> b) {
  final (short, long) = a.length <= b.length ? (a, b) : (b, a);
  final more = <String>[];
  var next = 0;
  for (final word in long) {
    if (next < short.length && short[next] == word) {
      next++;
    } else {
      more.add(word);
    }
  }
  if (next < short.length) return null;
  if (more.isEmpty) return 0;
  final few = short.length >= 3 && more.length <= 1 + long.length ~/ 8;
  return few && !more.any((w) => _changesMeaning.hasMatch(w) || _conditional.hasMatch(w)) ? more.length : null;
}

/// Change one line of the summary. Throws a StateError when it is not there any more.
MeetingNotes updateMeetingNote(
  Meeting meeting,
  String id,
  MeetingNoteExcerpt Function(MeetingNoteExcerpt line) update,
) => updateMeetingNotes(meeting, {id}, update);

/// Change the lines with these [ids], or none: throws a StateError when one is not there any more.
/// [update] gets them with the names the voices have now. "Speaker 3" stays "Speaker 3" in the file.
MeetingNotes updateMeetingNotes(
  Meeting meeting,
  Set<String> ids,
  MeetingNoteExcerpt Function(MeetingNoteExcerpt line) update,
) => editMeetingNotes(meeting, (current) {
  final shown = {for (final line in current?.named(meeting).excerpts ?? const <MeetingNoteExcerpt>[]) line.id: line};
  if (current == null || !ids.every(shown.containsKey)) {
    throw StateError('This line changed. Open the meeting again to see the current summary.');
  }
  MeetingNoteExcerpt changed(MeetingNoteExcerpt entry) {
    final before = shown[entry.id]!, next = update(before);
    return next.copyWith(
      summary: next.summary == before.summary ? entry.summary : null,
      owner: next.owner == before.owner ? entry.owner : next.owner,
    );
  }

  return current.copyWith(
    excerpts: [for (final entry in current.excerpts) ids.contains(entry.id) ? changed(entry) : entry],
  );
})!;

/// Put a line on the summary by hand: typed, or picked from the transcript, when [start] and
/// [sourceText] say where it was said. A passage the app listed moves; a line someone changed about it
/// under another heading stays as well. The new line is the last one.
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
      ? notes.shown.any((e) => e.id == noteId(start, said) && e.touched && e.kind != kind)
            ? noteId(start, '${kind.name}: $said')
            : noteId(start, said)
      : 'added-${_digest([DateTime.now().microsecondsSinceEpoch, notes.excerpts.length, line])}';
  final entry = MeetingNoteExcerpt(
    id: id,
    kind: kind,
    sourceText: fromTranscript ? said : line,
    start: fromTranscript ? start : 0,
    speaker: speaker,
    editedText: line, // version 0.4 drops a line without it when it writes the summary again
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

/// One sentence, who said it and where.
class _Source {
  _Source({
    required this.start,
    required this.end,
    required this.text,
    required this.turn,
    required this.rest,
    required this.terms,
    this.speaker,
    this.voice,
  });

  final double start;

  /// Where its passage ends, and which passage that is.
  final double end;
  final int turn;
  final String text;

  /// The speaker's name, only when it is confirmed or automatic.
  final String? speaker;
  final String? voice;

  /// How many words the same passage has after it.
  final int rest;

  /// The words that carry its subject, in small letters.
  final Set<String> terms;

  /// What [_standing] found.
  (double, String)? alone;
}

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
    var wordIndex = 0, after = 0;
    for (final sentence in _sentence.allMatches(text)) {
      final quote = sentence[0]!.trim();
      while (after < wordMatches.length && wordMatches[after].start < sentence.end) {
        after++;
      }
      final terms = {for (final word in _topicWords(quote)) word.toLowerCase()};
      if (quote.length > 450 ||
          (terms.isEmpty && !_ratified.hasMatch(quote))) {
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
      final end = turn['end'];
      yield _Source(
        start: hasTiming ? at.toDouble() : start.toDouble(),
        end: end is num && end >= start ? end.toDouble() : start.toDouble(),
        text: quote,
        turn: i,
        terms: terms,
        rest: wordMatches.length - after,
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
  if (_recommendation.hasMatch(text)) {
    // "We should talk." recommends nothing.
    final about = _topicWords(text).where((w) => !_vague.contains(w.toLowerCase()));
    return about.length < 2 ? MeetingNoteKind.overview : MeetingNoteKind.recommendation;
  }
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
  if (_settles(_clean(text)) > 0) return MeetingNoteKind.decision;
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

MeetingNotes generateMeetingNotes(
  Meeting meeting, {
  MeetingNotesTemplate template = MeetingNotesTemplate.general,
  MeetingNotes? previous,
}) {
  final sources = _sources(meeting).toList();
  final talk = _Talk(meeting, sources);
  final people = FollowUpPeople(meeting);
  final kinds = <_Source, MeetingNoteKind>{};
  final tasks = <_Source, _Task>{};
  for (final (i, source) in sources.indexed) {
    var kind = _kind(source.text, template);
    if (!_settledKinds.contains(kind)) {
      final task = _task(source, talk);
      if (task != null && (task.sure || !_inProcedure(sources, i))) {
        tasks[source] = task;
        kind = MeetingNoteKind.action;
      }
    }
    kinds[source] = kind;
  }
  final links = _resolveOutcomes(sources, kinds, tasks);
  final excerpts = <MeetingNoteExcerpt>[];
  final frequency = <String, int>{};
  final seen = <(MeetingNoteKind, String)>{};
  final found = <MeetingNoteKind, List<_Source>>{};

  void addExcerpt(MeetingNoteKind kind, _Source source) {
    final task = tasks[source];
    excerpts.add(
      MeetingNoteExcerpt(
        id: noteId(source.start, source.text),
        kind: kind,
        sourceText: source.text,
        start: source.start,
        speaker: source.speaker,
        summary: _brief(source, kind, links[source], task),
        relatedStarts: {
          for (final item in links[source] ?? const <_Source>[])
            if (item.start != source.start) item.start,
        }.toList(),
        owner: task == null
            ? null
            : task.mine
            ? source.speaker
            // "Riley Chen?" when the app only suggests that name: it can still turn out to be someone else.
            : people._called(task.owner)?.label,
        due: task?.due,
      ),
    );
  }

  for (final source in sources) {
    var kind = kinds[source]!;
    final related = links[source];
    if (related?.isEmpty == true) continue;
    if (related != null && _ratified.hasMatch(source.text)) {
      kind = MeetingNoteKind.decision;
    }
    if (!seen.add((
      kind,
      kind == MeetingNoteKind.action
          ? '${source.voice}:${source.speaker}:${source.text.toLowerCase()}'
          : source.text.toLowerCase(),
    ))) {
      continue;
    }
    for (final word in source.terms) {
      frequency.update(word, (n) => n + 1, ifAbsent: () => 1);
    }
    // A statement that answers an earlier question is worth showing whatever else it is.
    if (kind == MeetingNoteKind.overview && related != null) {
      addExcerpt(kind, source);
      continue;
    }
    (found[kind] ??= []).add(source);
  }

  /// The [most] lines with the best score, in the order they were said.
  void best(MeetingNoteKind kind, int most, double Function(_Source) score) {
    final ranked = [
      for (final (i, source) in (found[kind] ?? const <_Source>[]).indexed)
        (i, source, score(source)),
    ].where((e) => e.$3 > 0).toList()
      ..sort((a, b) {
        final order = b.$3.compareTo(a.$3);
        return order != 0 ? order : a.$1.compareTo(b.$1);
      });
    for (final (_, source, _) in ranked.take(most)) {
      addExcerpt(kind, source);
    }
  }

  best(MeetingNoteKind.action, 10, (source) => tasks[source]!.score);
  best(
    MeetingNoteKind.decision,
    6,
    (source) => math.max(3.5, _settles(_clean(source.text))),
  );
  for (final kind in found.keys.toList()) {
    if (!_picked.contains(kind)) best(kind, 6, (_) => 1);
  }
  for (final question in _openQuestions(
    found[MeetingNoteKind.question] ?? const [],
    talk,
  )) {
    addExcerpt(MeetingNoteKind.question, question);
  }
  for (final point in _keyPoints(
    found[MeetingNoteKind.overview] ?? const [],
    frequency,
    excerpts.isEmpty ? 6 : 5,
    alone: excerpts.isEmpty,
  )) {
    addExcerpt(MeetingNoteKind.overview, point);
  }

  final phrases = _phrases(sources, frequency, talk.words);
  final topics = _outline(sources, phrases, frequency);
  excerpts.sort(_inOrder);
  return keepEdits(
    MeetingNotes(
      sourceDigest: meetingNotesSourceDigest(meeting),
      template: template,
      suggestedTitle: _title(sources, phrases, topics),
      excerpts: excerpts,
      revision: quickSummaryRevision,
      topics: [for (final (topic, _) in topics) topic],
    ),
    previous,
    meeting,
  );
}

const _settledKinds = {
  MeetingNoteKind.deferred,
  MeetingNoteKind.recommendation,
  MeetingNoteKind.decision,
};
const _picked = {
  MeetingNoteKind.action,
  MeetingNoteKind.decision,
  MeetingNoteKind.question,
  MeetingNoteKind.overview,
};

/// The line under a meeting in the list.
class RecapPreview {
  const RecapPreview(this.text, {this.followUp = false, this.who});
  final String text;

  /// It is something to do, and [who] has to do it (null when nobody can tell).
  final bool followUp;
  final FollowUpPerson? who;

  /// "To do" is only for [you], the person using this device; what someone else has to do says who.
  String shown(String? you) => !followUp
      ? text
      : who == null
      ? 'Follow-up: $text'
      : '${who!.isYou(you) ? 'To do' : who!.label}: $text';
}

/// The line under a meeting in the list: what a language model says it was about, else a decision, a
/// follow-up or a key point. A transcript edit can make it obsolete, so only a current one counts.
/// [done] holds the ids of finished follow-ups.
RecapPreview? previewOf(Meeting meeting, MeetingNotes? notes, FollowUpPeople people, {Set<String> done = const {}}) {
  if (meeting.working != null || meeting.turns.isEmpty) return null;
  if (notes == null) return null;
  notes = notes.named(meeting);
  final about = (notes.short ?? notes.overview)?.replaceAll(_whiteSpace, ' ').trim() ?? '';
  if (about.isNotEmpty) return notes.isStale(meeting) ? null : RecapPreview(about);
  final lines = notes.shown.where((entry) => entry.hasSource && !done.contains(entry.id)).toList();
  final line = [
    for (final kind in const [
      MeetingNoteKind.decision,
      MeetingNoteKind.action,
      MeetingNoteKind.overview,
    ])
      ?lines.where((entry) => entry.kind == kind).firstOrNull,
    ...lines,
  ].firstOrNull;
  if (line == null || notes.isStale(meeting)) return null;
  final text = line.text.replaceAll(_whiteSpace, ' ').trim();
  return line.kind == MeetingNoteKind.action
      ? RecapPreview(text, followUp: true, who: people.whoHas(line))
      : RecapPreview(text);
}

/// [previewOf] a meeting that is not in the list's index, as [you] see it.
String? recapPreview(Meeting meeting, {String? you}) =>
    previewOf(meeting, readMeetingNotes(meeting), FollowUpPeople(meeting))?.shown(you);
