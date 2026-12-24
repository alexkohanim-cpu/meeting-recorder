// Which local language model writes summaries, if any. The app's own quick summary needs none.
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../engine/library.dart';
import '../engine/local_recap.dart';
import '../engine/meeting_notes.dart';

/// Writes a whole summary with a language model running on this computer.
abstract class SummaryWriter {
  /// What the summary screen calls it, e.g. "gpt-oss 20b".
  String get label;

  /// Throws when nothing it wrote could be checked against the transcript; the notes stay as they were.
  Future<MeetingNotes> summarize(
    Meeting meeting,
    MeetingNotes? previous,
    void Function(int step, int total) progress,
  );
  void cancel();
}

/// A model already installed on this computer.
class LocalModel {
  const LocalModel(this.name, this.bytes);
  final String name;
  final int bytes;
}

/// A summary being written right now, so any screen can show how far it is.
class SummaryRun {
  SummaryRun(this.folder, this.writer);
  final String folder;
  final SummaryWriter writer;
  int step = 0, total = 0;
}

class SummaryModel extends ChangeNotifier {
  static final instance = SummaryModel();

  String? _chosen;
  bool _automatic = false;
  void Function(String? model, bool automatic)? _save;

  /// The model picked in Summary settings; null for the quick summary only.
  String? get chosen => _chosen;

  /// Write the summary with [chosen] after every transcript.
  bool get automatic => _chosen != null && _automatic;

  void load({
    String? model,
    bool automatic = false,
    void Function(String? model, bool automatic)? save,
  }) {
    _chosen = model;
    _automatic = automatic;
    _save = save;
    notifyListeners();
  }

  void choose(String? model, {bool? automatic}) {
    _chosen = model;
    _automatic = automatic ?? _automatic;
    _save?.call(_chosen, _automatic);
    notifyListeners();
  }

  /// Models on this computer; empty when there is no local model service.
  Future<List<LocalModel>> installed() async => const [];

  /// The summary being written now. One at a time: a model needs most of the computer.
  SummaryRun? get run => _run;
  SummaryRun? _run;

  /// Write [meeting]'s summary with the chosen model and save it, keeping everything someone changed
  /// by hand, also while it was being written. It carries on when its screen closes. Returns null when
  /// it was saved or stopped, or a sentence on what went wrong; the summary is then as it was.
  Future<String?> write(Meeting meeting) async {
    final using = writer();
    if (using == null) return 'Choose a summary model first.';
    if (_run != null) return 'Another summary is being written. Try again when it is done.';
    final run = _run = SummaryRun(meeting.folder, using);
    notifyListeners();
    try {
      final written = await using.summarize(meeting, readMeetingNotes(meeting), (step, total) {
        if (_run != run) return;
        run
          ..step = step
          ..total = total;
        notifyListeners();
      });
      if (_run != run) return null;
      final now = readMeeting(Directory(meeting.folder));
      if (now == null || now.working != null || workingOn(now.folder) != null || written.isStale(now)) {
        return 'The transcript changed while the summary was being written. Write it again.';
      }
      final latest = readMeetingNotes(now);
      saveMeetingNotes(now, keepEdits(written, latest, now), checkPrevious: true, previous: latest);
      return null;
    } catch (_) {
      return _run != run ? null : 'The model could not write this summary. What you had is unchanged.';
    } finally {
      if (_run == run) {
        _run = null;
        notifyListeners();
      }
    }
  }

  /// Stop the summary being written; what was there stays.
  void stop() {
    final run = _run;
    if (run == null) return;
    _run = null;
    run.writer.cancel();
    notifyListeners();
  }

  /// The writer to use now, or null when only the quick summary is available.
  SummaryWriter? writer() {
    final local = LocalRecap.configured();
    return local == null ? null : _LlamaWriter(local);
  }
}

class _LlamaWriter implements SummaryWriter {
  _LlamaWriter(this._recap);
  final LocalRecap _recap;

  @override
  String get label => 'the local model';

  @override
  Future<MeetingNotes> summarize(
    Meeting meeting,
    MeetingNotes? previous,
    void Function(int step, int total) progress,
  ) => _recap.summarize(meeting, previous, progress);

  @override
  void cancel() => _recap.cancel();
}
