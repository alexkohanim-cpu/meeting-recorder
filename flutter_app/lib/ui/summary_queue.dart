// Summaries by a language model that have to wait: until a transcript is ready, or a recording is over.
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../engine/library.dart';
import '../engine/meeting_notes.dart';
import 'summary_model.dart';

Meeting? _read(String folder) => readMeeting(Directory(folder));

/// Whether a language model wrote [meeting]'s summary, for the transcript as it is now.
bool hasAccount(Meeting meeting) {
  final notes = readMeetingNotes(meeting);
  return notes?.model != null && !notes!.isStale(meeting);
}

/// The meeting in a folder when a model wrote its summary and somebody changed names or words since, or
/// when it was to get its [first] one while they did.
Meeting? _outdated((String folder, bool first) which) {
  final meeting = _read(which.$1);
  if (meeting == null || meeting.turns.isEmpty) return null;
  final notes = readMeetingNotes(meeting);
  return (notes?.model == null ? which.$2 : notes!.isStale(meeting)) ? meeting : null;
}

/// A model needs most of the computer: it writes when nothing is being recorded or transcribed, and
/// makes way for a recording.
class SummaryQueue {
  SummaryQueue({
    required this.model,
    required this.recording,
    required this.transcribing,
    required this.onDone,
    this.onWait,
    this.open = _never,
  }) {
    model.addListener(look);
  }
  final SummaryModel model;
  final bool Function() recording, transcribing;

  /// Whether somebody has [folder] on the screen: while they correct it, writing would have to start over.
  final bool Function(String folder) open;
  static bool _never(String _) => false;

  /// One was finished; [error] says what went wrong.
  final void Function(Meeting meeting, String? error) onDone;

  /// A summary someone asked for now waits until the recording is over.
  final void Function()? onWait;

  final _waiting = <String>{}; // folders
  final _asked = <String>{}; // the ones someone asked for: written also when "after every transcript" is off
  final _changed = <String>{}; // somebody was in these: perhaps corrected since a model wrote their summary
  final _first = <String>{}; // of those: corrected while it wrote the first one, which was not saved
  final _older = <String>[]; // meetings from before, that someone wants real summaries of: after all others
  int _olderAll = 0;
  String? _writing;
  bool _disposed = false;

  /// How far the older meetings are; null when there are none to write.
  ({int done, int all})? get older =>
      _olderAll == 0 ? null : (done: _olderAll - _older.length - (_writingOlder ? 1 : 0), all: _olderAll);
  bool _writingOlder = false;
  int _failed = 0; // in a row

  /// Write the summaries of [folders] too, in this order, whenever there is nothing else to do.
  void addOlder(Iterable<String> folders) {
    for (final folder in folders) {
      if (folder == _writing || _waiting.contains(folder) || _older.contains(folder)) continue;
      _older.add(folder);
      _olderAll++;
    }
    look();
  }

  /// No more older ones; the one being written stops too.
  void stopOlder() {
    _older.clear();
    _olderAll = 0;
    if (_writingOlder) model.stop();
  }

  /// [folder] has a new transcript.
  void add(String folder) {
    if (model.automatic) _waiting.add(folder);
  }

  Set<String>? _here; // the folders that had a transcript when last looked

  /// [folders] are all that have a transcript now. One that was not among them before came from another
  /// device, perhaps a phone, which cannot write a real summary: it gets one here. Not before
  /// [settled]: that device, or a third one, may still be sending its own.
  void arrived(Iterable<String> folders, {required bool settled}) {
    final before = _here, now = folders.toSet();
    if (before != null && model.automatic && !settled) return;
    _here = now;
    if (before == null || !model.automatic) return;
    final came = now.difference(before);
    if (came.isEmpty) return;
    _came.addAll(came);
    _waiting.addAll(came);
    look();
  }

  final _came = <String>{}; // of the waiting ones: here from another device, perhaps with a real summary

  /// Somebody was in [folder], or got changes to it from another device. Should names or words be different
  /// from what a model wrote about, it writes again, so that a summary never waits for a button.
  void changed(String folder) {
    if (!model.automatic || folder == _writing || _waiting.contains(folder)) return;
    _changed.add(folder);
    look();
  }

  bool get _free => !_disposed && !recording() && !transcribing();

  /// Start the next one if it can; call it when a recording or a transcript starts or ends.
  Future<void> look() async {
    if (model.run case final run? when recording()) {
      // Again from the start once the recording is done.
      _writingOlder && run.folder == _writing ? _older.insert(0, run.folder) : _waiting.add(run.folder);
      final asked = run.folder != _writing;
      if (asked) _asked.add(run.folder);
      model.stop();
      if (asked) onWait?.call();
      return;
    }
    if (_writing != null || model.run != null || !_free) return;
    final next = _waiting.where((f) => model.automatic || _asked.contains(f)).firstOrNull;
    final changed = next != null ? null : _changed.where((f) => !open(f)).firstOrNull;
    if (changed != null) return _again(changed);
    final folder = next ?? _older.firstOrNull;
    if (folder == null) {
      _olderAll = 0;
      return;
    }
    _writing = folder;
    _writingOlder = next == null;
    _waiting.remove(folder);
    _older.remove(folder);
    try {
      final meeting = await compute(_read, folder);
      if (meeting != null && !_free) {
        _writingOlder ? _older.insert(0, folder) : _waiting.add(folder);
        return;
      }
      // Another device may have sent a real one meanwhile.
      if (meeting != null && !((_came.remove(folder) || _writingOlder) && hasAccount(meeting))) {
        final error = await model.write(meeting);
        if (error == SummaryModel.changedMeanwhile && !_asked.contains(folder)) {
          _changed.add(folder);
          _first.add(folder);
        } else if (!_disposed && !_waiting.contains(folder) && !_older.contains(folder)) {
          _failed = error == null ? 0 : _failed + 1;
          // One of many that fails is no news. Two in a row: the model is gone, and so are the others.
          if (_writingOlder && _failed == 2) stopOlder();
          if (error == null || !_writingOlder || _failed == 2) onDone(meeting, error);
        }
      }
      if (!_waiting.contains(folder)) _asked.remove(folder);
    } finally {
      _writing = null;
      _writingOlder = false;
    }
    await look();
  }

  Future<void> _again(String folder) async {
    _writing = folder;
    _changed.remove(folder);
    try {
      final meeting = await compute(_outdated, (folder, _first.contains(folder)));
      if (meeting != null && !_free) _changed.add(folder);
      if (!_free) return;
      if (meeting != null) {
        final error = await model.write(meeting);
        if (error == SummaryModel.changedMeanwhile) {
          _changed.add(folder);
        } else {
          _first.remove(folder);
          // Nobody asked for it, so a failure is no news: the page still says that it is old.
          if (error == null && !_disposed) onDone(meeting, null);
        }
      }
    } catch (_) {
      // Its files cannot be read just now: the page says so when somebody opens it.
    } finally {
      _writing = null;
    }
    await look();
  }

  void dispose() {
    _disposed = true;
    model.removeListener(look);
  }
}
