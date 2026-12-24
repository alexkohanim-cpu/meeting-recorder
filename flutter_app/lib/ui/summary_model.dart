// Which local language model writes summaries, if any. The app's own quick summary needs none.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../engine/library.dart';
import '../engine/local_recap.dart';
import '../engine/meeting_notes.dart';
import '../engine/ollama_recap.dart';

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
  const LocalModel(this.name, this.bytes, {this.suggested = false});
  final String name;
  final int bytes;

  /// A good first choice: writes well and is not needlessly big.
  final bool suggested;

  /// "gpt-oss 20b"
  String get label => modelLabel(name);

  /// "14 GB"
  String get size => bytes >= 9.5e8 ? '${(bytes / 1e9).round()} GB' : '${(bytes / 1e6).round()} MB';
}

/// A summary being written right now, so any screen can show how far it is.
class SummaryRun {
  SummaryRun(this.folder, this.writer);
  final String folder;
  final SummaryWriter writer;
  int step = 0, total = 0;

  /// What it is doing now, for the screen: "Reading the transcript".
  String get doing {
    if (total == 0) return 'Starting the model';
    if (writer is! _OllamaWriter) return total == 1 ? 'Writing the summary' : 'Writing part $step of $total';
    if (step == total) return 'Checking the summary';
    final parts = total ~/ 2, part = (step + 1) ~/ 2;
    final reading = step.isOdd;
    if (parts == 1) return reading ? 'Reading the transcript' : 'Writing the summary';
    return '${reading ? 'Reading' : 'Writing'} part $part of $parts';
  }
}

class SummaryModel extends ChangeNotifier {
  static final instance = SummaryModel();

  /// Replaced in tests.
  Ollama ollama = Ollama();

  /// Whether a recording is running; the library screen sets this. A model takes the memory and
  /// processor time a recording needs, so no summary starts while it is true.
  bool Function() recording = () => false;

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
  Future<List<LocalModel>> installed() async {
    final models = await ollama.models();
    final best = suggestedModel(models)?.name;
    return [for (final m in models) LocalModel(m.name, m.bytes, suggested: m.name == best)]..sort((a, b) {
      if (a.suggested != b.suggested) return a.suggested ? -1 : 1;
      return a.label.toLowerCase().compareTo(b.label.toLowerCase());
    });
  }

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
    if (recording()) return 'A recording is running. Write the summary when it ends.';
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
    } on SummaryProblem catch (problem) {
      return _run != run ? null : problem.message;
    } catch (_) {
      return _run != run ? null : 'The model could not write this summary. What you had is unchanged.';
    } finally {
      if (_run == run) {
        _run = null;
        notifyListeners();
      }
      unawaited(writeWaiting());
    }
  }

  final _waiting = <String>{};

  /// [meeting] has a new transcript: write its summary, if Summary settings say so, once no other
  /// summary is being written and no recording is running.
  void transcribed(Meeting meeting) {
    if (!automatic) return;
    _waiting.add(meeting.folder);
    unawaited(writeWaiting());
  }

  /// Write the next summary that had to wait. The library screen calls this when a recording ends.
  Future<void> writeWaiting() async {
    if (_waiting.isEmpty || _run != null || recording()) return;
    final folder = _waiting.first;
    _waiting.remove(folder);
    final meeting = _chosen == null ? null : readMeeting(Directory(folder));
    if (meeting == null || meeting.turns.isEmpty) return writeWaiting();
    await write(meeting);
  }

  /// A recording has just started and needs the computer: write this summary again when it ends.
  void makeRoom() {
    if (_run case final run?) {
      _waiting.add(run.folder);
      stop();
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
    if (_chosen case final name? when Ollama.supported) return _OllamaWriter(ollama, name);
    final local = LocalRecap.configured();
    return local == null ? null : _LlamaWriter(local);
  }
}

class _OllamaWriter implements SummaryWriter {
  _OllamaWriter(Ollama ollama, this.name) : _recap = OllamaRecap(ollama, name);
  final String name;
  final OllamaRecap _recap;

  @override
  String get label => modelLabel(name);

  @override
  Future<MeetingNotes> summarize(
    Meeting meeting,
    MeetingNotes? previous,
    void Function(int step, int total) progress,
  ) => _recap.summarize(meeting, previous, progress);

  @override
  void cancel() => _recap.cancel();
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
