import 'dart:io';

import 'package:path/path.dart' as p;

import 'calendar_match.dart';
import 'library.dart';
import 'meeting_metadata.dart';
import 'meeting_notes.dart';

const _historyKey = 'recorderHistory';

class MeetingHistory {
  const MeetingHistory({
    this.series = '',
    this.completed = const {},
    this.carryovers = const [],
  });

  final String series;
  final Set<String> completed;
  final List<FollowUpSource> carryovers;

  bool includes(FollowUpSource source, List<MeetingFollowUp> available) {
    return carryovers.any((reference) {
      if (reference.sameFolderAction(source)) return true;
      // A cloud copy can land under a different folder name. Match a relocated copy only
      // if the original folder is absent and the capture time and action identify one copy.
      return reference.sameAction(source) &&
          !available.any((item) => reference.sameFolderAction(item.source)) &&
          available.where((item) => reference.sameAction(item.source)).length ==
              1;
    });
  }

  Map<String, Object> toJson() => {
    'version': 1,
    if (series.isNotEmpty) 'series': series,
    if (completed.isNotEmpty) 'completed': completed.toList()..sort(),
    if (carryovers.isNotEmpty)
      'carryovers': carryovers.map((source) => source.toJson()).toList(),
  };
}

class FollowUpSource {
  const FollowUpSource(this.folder, this.started, this.actionId);

  final String folder;
  final DateTime started;
  final String actionId;

  bool sameFolderAction(FollowUpSource other) =>
      folder == other.folder && actionId == other.actionId;

  bool sameAction(FollowUpSource other) =>
      started.isAtSameMomentAs(other.started) && actionId == other.actionId;

  Map<String, Object> toJson() => {
    'folder': folder,
    'started': started.toUtc().toIso8601String(),
    'action': actionId,
  };

  static FollowUpSource? fromJson(Object? value) {
    if (value is! Map ||
        value['folder'] is! String ||
        value['started'] is! String ||
        value['action'] is! String) {
      return null;
    }
    final started = DateTime.tryParse(value['started'] as String);
    if (started == null) return null;
    return FollowUpSource(
      value['folder'] as String,
      started,
      value['action'] as String,
    );
  }
}

class MeetingFollowUp {
  const MeetingFollowUp(
    this.meeting,
    this.excerpt,
    this.completed,
    this.sourceCurrent,
  );

  final Meeting meeting;
  final MeetingNoteExcerpt excerpt;
  final bool completed;
  final bool sourceCurrent;

  FollowUpSource get source =>
      FollowUpSource(meeting.id, meeting.started, excerpt.id);
}

MeetingHistory readMeetingHistory(Meeting meeting) {
  final data = readMeetingMetadata(meeting.folder)[_historyKey];
  if (data is! Map || data['version'] != 1) return const MeetingHistory();
  return MeetingHistory(
    series: data['series'] is String ? (data['series'] as String).trim() : '',
    completed:
        (data['completed'] is List ? data['completed'] as List : const [])
            .whereType<String>()
            .toSet(),
    carryovers: [
      for (final entry
          in data['carryovers'] is List ? data['carryovers'] as List : const [])
        if (FollowUpSource.fromJson(entry) case final FollowUpSource source)
          source,
    ],
  );
}

void setMeetingSeries(Meeting meeting, String series) {
  final existing = readMeetingHistory(meeting);
  _save(
    meeting,
    MeetingHistory(
      series: series.trim(),
      completed: existing.completed,
      carryovers: existing.carryovers,
    ),
  );
}

void setFollowUpCompleted(MeetingFollowUp item, bool completed) {
  final meeting = item.meeting;
  // A newer recap may have changed or withdrawn a suggestion while the list was open.
  final stillApproved = _approvedActions(meeting)
      .any((action) => action.id == item.excerpt.id);
  if (!stillApproved) {
    throw StateError(
      'This follow-up changed. Reopen the list to see the current recap.',
    );
  }
  final existing = readMeetingHistory(meeting);
  final ids = {...existing.completed};
  if (completed) {
    ids.add(item.excerpt.id);
  } else {
    ids.remove(item.excerpt.id);
  }
  _save(
    meeting,
    MeetingHistory(
      series: existing.series,
      completed: ids,
      carryovers: existing.carryovers,
    ),
  );
}

/// Check off or reopen a follow-up on the summary. Checking off one the app only suggested keeps it.
void setActionDone(Meeting meeting, String id, bool done) {
  if (done) {
    updateMeetingNote(meeting, id, (entry) => entry.copyWith(approved: true));
  }
  final existing = readMeetingHistory(meeting);
  final ids = {...existing.completed};
  if (!(done ? ids.add(id) : ids.remove(id))) return;
  _save(
    meeting,
    MeetingHistory(
      series: existing.series,
      completed: ids,
      carryovers: existing.carryovers,
    ),
  );
}

void carryFollowUp(Meeting target, MeetingFollowUp item) {
  if (target.folder == item.meeting.folder) return;
  final sourceMeeting = readMeeting(Directory(item.meeting.folder));
  final notes = sourceMeeting == null ? null : readMeetingNotes(sourceMeeting);
  final approved = notes?.excerpts.any(
    (action) =>
        action.id == item.excerpt.id &&
        _isApprovedAction(action) &&
        action.hasSource,
  );
  if (sourceMeeting == null ||
      notes == null ||
      notes.isStale(sourceMeeting) ||
      approved != true) {
    throw StateError(
      'Review the updated recap before carrying this follow-up.',
    );
  }
  if (readMeetingHistory(sourceMeeting).completed.contains(item.excerpt.id)) {
    return;
  }
  final existing = readMeetingHistory(target);
  final source = FollowUpSource(
    sourceMeeting.id,
    sourceMeeting.started,
    item.excerpt.id,
  );
  if (existing.carryovers.any(
    (reference) => reference.sameFolderAction(source),
  )) {
    return;
  }
  _save(
    target,
    MeetingHistory(
      series: existing.series,
      completed: existing.completed,
      carryovers: [...existing.carryovers, source],
    ),
  );
}

void _save(Meeting meeting, MeetingHistory history) {
  final marker = File(p.join(meeting.folder, workingFile));
  if (workingOn(meeting.folder) != null || marker.existsSync()) {
    throw StateError(
      'The meeting is being updated. Try again when it finishes.',
    );
  }
  final metadata = readMeetingMetadata(meeting.folder);
  if (metadata['finished'] == false) {
    throw StateError('Finish recording before editing history.');
  }
  final existing = metadata[_historyKey];
  if (existing != null && (existing is! Map || existing['version'] != 1)) {
    throw StateError('This device cannot edit that meeting history format.');
  }
  // Keep this metadata inside a file version 1 device sync already recognizes.
  writeMeetingMetadataValue(meeting.folder, _historyKey, history.toJson());
}

String _seriesKey(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

String? _seriesIdentity(Meeting meeting) {
  final manual = _seriesKey(readMeetingHistory(meeting).series);
  if (manual.isNotEmpty) return 'manual:$manual';
  final calendar = readCalendarLink(meeting)?.seriesKey;
  return calendar == null ? null : 'calendar:$calendar';
}

String? meetingSeriesLabel(Meeting meeting) {
  final manual = readMeetingHistory(meeting).series;
  return manual.isNotEmpty ? manual : readCalendarLink(meeting)?.seriesLabel;
}

List<Meeting> previousSeriesMeetings(
  Meeting current,
  Iterable<Meeting> meetings,
) {
  final target = _seriesIdentity(current);
  if (target == null) return [];
  return meetings
      .where(
        (meeting) =>
            meeting.folder != current.folder &&
            meeting.started.isBefore(current.started) &&
            _seriesIdentity(meeting) == target,
      )
      .toList()
    ..sort((left, right) => right.started.compareTo(left.started));
}

Iterable<MeetingNoteExcerpt> _approvedActions(Meeting meeting) =>
    (readMeetingNotes(meeting)?.excerpts ?? const <MeetingNoteExcerpt>[]).where(
      _isApprovedAction,
    );

bool _isApprovedAction(MeetingNoteExcerpt excerpt) =>
    excerpt.kind == MeetingNoteKind.action && excerpt.approved && !excerpt.removed;

/// Follow-ups still to do in one meeting: kept by someone, not checked off.
int openFollowUpCount(Meeting meeting) {
  final done = readMeetingHistory(meeting).completed;
  return _approvedActions(meeting)
      .where((action) => !done.contains(action.id))
      .length;
}

List<MeetingFollowUp> meetingFollowUps(Iterable<Meeting> meetings) {
  final result = <MeetingFollowUp>[];
  for (final meeting in meetings) {
    final history = readMeetingHistory(meeting);
    final notes = readMeetingNotes(meeting);
    if (notes == null) continue;
    final current = !notes.isStale(meeting);
    for (final action in notes.excerpts.where(_isApprovedAction)) {
      result.add(
        MeetingFollowUp(
          meeting,
          action,
          history.completed.contains(action.id),
          current && action.hasSource,
        ),
      );
    }
  }
  // Sort with the exact folder as a tie-break. Conflict copies keep their own task state.
  return result..sort((left, right) {
    if (left.completed != right.completed) return left.completed ? 1 : -1;
    final byDate = right.meeting.started.compareTo(left.meeting.started);
    if (byDate != 0) return byDate;
    final byFolder = left.meeting.folder.compareTo(right.meeting.folder);
    return byFolder == 0
        ? left.excerpt.start.compareTo(right.excerpt.start)
        : byFolder;
  });
}

class TranscriptReference {
  const TranscriptReference(this.meeting, this.start, this.speaker, this.quote);

  final Meeting meeting;
  final double start;
  final String speaker;
  final String quote;
}

final _word = RegExp(r'[\p{L}\p{N}]+', unicode: true);
const _questionWords = {
  'a',
  'an',
  'and',
  'are',
  'about',
  'at',
  'be',
  'could',
  'did',
  'do',
  'does',
  'for',
  'from',
  'had',
  'has',
  'have',
  'how',
  'i',
  'in',
  'is',
  'it',
  'me',
  'of',
  'on',
  'or',
  'our',
  'said',
  'say',
  'show',
  'that',
  'the',
  'this',
  'to',
  'was',
  'we',
  'were',
  'what',
  'when',
  'where',
  'which',
  'who',
  'will',
  'with',
  'would',
  'you',
};

Set<String> _terms(String text) => {
  for (final word in _word.allMatches(text.toLowerCase()))
    if (!_questionWords.contains(word[0])) word[0]!,
};

/// Return transcript evidence in relevance order. Each quote is an original turn and lands
/// at the turn's actual audio offset. No result infers a date, speaker identity, or decision.
List<TranscriptReference> findTranscriptReferences(
  Iterable<Meeting> meetings,
  String question, {
  int limit = 25,
}) {
  final requested = _terms(question);
  if (requested.isEmpty || limit <= 0) return [];
  final hits = <(TranscriptReference, int)>[];
  for (final meeting in meetings) {
    for (final turn in meeting.turns) {
      final quote = turn['text'];
      final start = turn['start'];
      final speaker = turn['spk'];
      if (quote is! String ||
          start is! num ||
          !start.isFinite ||
          start < 0 ||
          speaker is! num) {
        continue;
      }
      // Prefer evidence with several matching terms over passages containing just one.
      final speakerId = speaker.toInt();
      final name = meeting.nameOf(speakerId);
      final confirmedName = meeting.guessed.containsKey('$speakerId')
          ? null
          : meeting.names['$speakerId'];
      final words = _terms(quote);
      final matched = words.intersection(requested).length;
      final nameMatch = confirmedName == null
          ? <String>{}
          : (_terms(confirmedName).intersection(requested)..removeAll(words));
      final score = matched * 2 + nameMatch.length;
      if (score == 0) continue;
      final label = meeting.guessed.containsKey('$speakerId')
          ? '$name (unconfirmed)'
          : name;
      hits.add((
        TranscriptReference(meeting, start.toDouble(), label, quote),
        score,
      ));
    }
  }
  hits.sort((left, right) {
    final relevance = right.$2.compareTo(left.$2);
    if (relevance != 0) return relevance;
    final date = right.$1.meeting.started.compareTo(left.$1.meeting.started);
    return date == 0 ? left.$1.start.compareTo(right.$1.start) : date;
  });
  return hits.take(limit).map((entry) => entry.$1).toList();
}
