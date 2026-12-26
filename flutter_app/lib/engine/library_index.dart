// The meeting list without re-reading the whole library. The window looks for changes every few
// seconds (a synced folder, another app); parsing every transcript each time cost a core on a Mac
// with 65 meetings. Here a pass compares file sizes and times, and reads only the meetings that changed.
// A first pass has everything to read, so it hands over the newest meetings first, then ever larger
// batches. All reading, and everything a row or a search needs, happens off the UI thread.
import 'dart:io';
import 'dart:isolate';
import 'package:path/path.dart' as p;
import 'bookmarks.dart' show readMeetingBookmarks;
import 'dates.dart';
import 'library.dart';
import 'meeting_history.dart' show FollowUp, MeetingSeries, readFollowUps, readMeetingSeries;
import 'meeting_notes.dart';

final _conflictCopy = RegExp(r'-conflict-[0-9a-f]{10}(?:-[0-9]+)?$');

/// A meeting with what its row and the search need, worked out once when its files change.
class LibraryEntry {
  LibraryEntry._(this.meeting, this.people, this.ready, this.preview, this.open, this.summary, this.searchText, this.oldSummary, this.series);

  /// Reads the meeting's files: never on the UI thread for a whole library.
  factory LibraryEntry.of(Meeting m) {
    final notes = readMeetingNotes(m)?.named(m), who = FollowUpPeople(m);
    final summary = [if (notes != null) ..._summaryLines(notes, who), ..._typedNotes(m)];
    final followUps = notes == null ? const <FollowUp>[] : readFollowUps(m, who);
    return LibraryEntry._(
      m,
      _peopleLine(m),
      m.ready,
      previewOf(m, notes, who, done: {for (final item in followUps) if (item.done) item.line.id}),
      [for (final item in followUps) if (item.open) item.who],
      summary,
      [m.title, dateWords(m.started), ...m.names.values, ...summary, for (final t in m.turns) '${t['text']}'].join('\n').toLowerCase(),
      needsQuickSummary(m, notes),
      readMeetingSeries(m),
    );
  }

  final Meeting meeting;
  final String people; // "Jordan Lee, Sam Park", else "3 people"
  final bool ready; // has a transcript
  final RecapPreview? preview; // the recap line
  final List<FollowUpPerson?> open; // who has each open follow-up: whether that is "you" can change without the files
  final List<String> summary; // every line of the summary and every note typed while recording, as written
  final String searchText; // all a search looks through, in lower case
  final bool oldSummary; // the app can write a better one by itself
  final MeetingSeries series; // which meetings it belongs with

  String get id => meeting.id;
  bool get conflictCopy => _conflictCopy.hasMatch(id);

  static List<String> _summaryLines(MeetingNotes notes, FollowUpPeople people) => [
        ?notes.overview,
        for (final line in notes.shown)
          // Not "Speaker 3": a search for that word would find every meeting.
          switch (line.kind == MeetingNoteKind.action ? people.whoHas(line) : null) {
            final who? when who.named => '${who.label}: ${line.text}',
            _ => line.text,
          },
        for (final topic in notes.topics) topic.summary == null ? topic.title : '${topic.title}: ${topic.summary}',
        if (notes.personalNotes.trim().isNotEmpty) notes.personalNotes.trim(),
      ];

  static List<String> _typedNotes(Meeting m) {
    try {
      return [for (final mark in readMeetingBookmarks(m.folder)) if (mark.note.isNotEmpty) mark.note];
    } on FormatException {
      return const []; // written by a newer version; the rest of the meeting is still found
    }
  }

  /// Names someone confirmed say more than a number; guesses are left out until confirmed.
  static String _peopleLine(Meeting m) {
    final int count;
    try {
      (count, _) = m.people;
    } catch (_) {
      return ''; // a damaged transcript must not cost the list its other meetings
    }
    final named = {
      for (final spk in m.speakerOrder)
        if ((m.names['$spk']?.isNotEmpty ?? false) && (!m.guessed.containsKey('$spk') || m.automatic.contains('$spk'))) m.names['$spk']!,
    }.toList();
    if (named.isEmpty) return count == 0 ? '' : '$count ${count == 1 ? 'person' : 'people'}';
    final more = count - named.length.clamp(0, 2);
    return named.take(2).join(', ') + (more > 0 ? ' +$more' : '');
  }
}

/// [waiting]: folders that also changed but were left for the next batch.
typedef LibraryChanges = ({Map<String, String> signatures, List<LibraryEntry> changed, Set<String> waiting});

/// What readMeeting depends on, as text: equal signatures mean an identical Meeting.
String meetingSignature(Directory d) {
  final out = StringBuffer();
  void add(String name, {bool size = true}) {
    final s = FileStat.statSync(p.join(d.path, name));
    if (s.type == FileSystemEntityType.notFound) return;
    out.write('$name:${size ? '${s.size}:${s.modified.microsecondsSinceEpoch}' : ''};');
  }

  add('transcript.json');
  final transcribed = out.isNotEmpty;
  add('meeting.json');
  // Without a transcript the length comes from the audio's size.
  for (final name in ['audio.wav', 'mic.pcm']) {
    add(name, size: !transcribed);
  }
  for (final name in ['audio.flac', 'computer.pcm']) {
    add(name, size: false);
  }
  // Whether another app still works on it depends on that process, not on the file: always look.
  if (File(p.join(d.path, workingFile)).existsSync()) out.write('working:${DateTime.now().microsecondsSinceEpoch}');
  return out.toString();
}

/// Read the meetings whose signature differs from [known] (folder name -> signature), newest first
/// and at most [limit] of them.
LibraryChanges scanChanges(String notes, Map<String, String> known, {int? limit}) {
  final signatures = <String, String>{};
  final changed = <LibraryEntry>[], waiting = <String>{};
  final dir = Directory(notes);
  if (!dir.existsSync()) return (signatures: signatures, changed: changed, waiting: waiting);
  // Folder names start with the date and time: the newest sort last.
  final folders = [
    for (final e in dir.listSync())
      if (e is Directory && !p.basename(e.path).startsWith('.')) e,
  ]..sort((a, b) => b.path.compareTo(a.path));
  for (final e in folders) {
    final id = p.basename(e.path);
    final signature = meetingSignature(e); // taken before reading: a write in between is seen next time
    if (known[id] == signature) {
      signatures[id] = signature;
      continue;
    }
    if (limit != null && changed.length >= limit) {
      waiting.add(id);
      continue;
    }
    final m = readMeeting(e);
    if (m == null) continue;
    signatures[id] = signature;
    changed.add(LibraryEntry.of(m));
  }
  return (signatures: signatures, changed: changed, waiting: waiting);
}

class LibraryIndex {
  LibraryIndex(this.notes, {this.onChanged});
  final String notes;

  /// Called after every batch that changed the list, before [refresh] completes.
  final void Function()? onChanged;

  /// Enough rows to fill a tall window, few enough to be there at once.
  static const firstBatch = 8;

  /// Newest first. A meeting that did not change stays the same object, so an open one is not rebuilt.
  List<LibraryEntry> entries = const [];
  List<Meeting> meetings = const [];

  /// The first batch has been read: an empty list means there are no meetings.
  bool started = false;

  /// Every meeting has been read once.
  bool complete = false;
  Map<String, String> _signatures = const {};
  Future<bool>? _running, _next;

  /// Look for changes; true when [meetings] is different. Never two passes at once: a call during a
  /// pass gets the one after it, which sees everything written before the call.
  Future<bool> refresh() {
    final next = _next;
    if (next != null) return next;
    final running = _running;
    if (running == null) return _start();
    return _next = running.then((_) {}, onError: (_) {}).then((_) {
      _next = null;
      return _start();
    });
  }

  Future<bool> _start() => _running = _pass().whenComplete(() => _running = null);

  Future<bool> _pass() async {
    var different = false;
    for (var limit = firstBatch;; limit *= 2) {
      final result = await _scan(notes, _signatures, limit);
      final done = result.waiting.isEmpty || result.changed.isEmpty;
      final news = !started || (done && !complete);
      started = true;
      if (done) complete = true;
      final merged = _merge(result);
      different |= merged;
      if (merged || news) onChanged?.call();
      if (done) return different;
    }
  }

  bool _merge(LibraryChanges result) {
    // One that changed but was not read again yet stays as it was until its batch comes.
    final kept = {
      ...result.signatures,
      for (final id in result.waiting) id: ?_signatures[id],
    };
    final gone = _signatures.keys.any((id) => !kept.containsKey(id));
    _signatures = kept;
    if (result.changed.isEmpty && !gone) return false;
    final fresh = {for (final e in result.changed) e.id};
    entries = [
      for (final e in entries)
        if (kept.containsKey(e.id) && !fresh.contains(e.id)) e,
      ...result.changed,
    ]..sort((a, b) => b.meeting.started.compareTo(a.meeting.started));
    meetings = [for (final e in entries) e.meeting];
    return true;
  }

  // Static: the closure must not carry this object (and every meeting) into the isolate.
  static Future<LibraryChanges> _scan(String notes, Map<String, String> known, int limit) =>
      Isolate.run(() => scanChanges(notes, known, limit: limit));
}
