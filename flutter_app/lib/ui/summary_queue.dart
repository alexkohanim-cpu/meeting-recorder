// Summaries by a language model that have to wait: until a transcript is ready, or a recording is over.
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../engine/library.dart';
import 'summary_model.dart';

Meeting? _read(String folder) => readMeeting(Directory(folder));

/// A model needs most of the computer: it writes when nothing is being recorded or transcribed, and
/// makes way for a recording.
class SummaryQueue {
  SummaryQueue({required this.model, required this.recording, required this.transcribing, required this.onDone, this.onWait}) {
    model.addListener(look);
  }
  final SummaryModel model;
  final bool Function() recording, transcribing;

  /// One was finished; [error] says what went wrong.
  final void Function(Meeting meeting, String? error) onDone;

  /// A summary someone asked for now waits until the recording is over.
  final void Function()? onWait;

  final _waiting = <String>{}; // folders
  final _asked = <String>{}; // the ones someone asked for: written also when "after every transcript" is off
  String? _writing;
  bool _disposed = false;

  /// [folder] has a new transcript.
  void add(String folder) {
    if (model.automatic) _waiting.add(folder);
  }

  bool get _free => !_disposed && !recording() && !transcribing();

  /// Start the next one if it can; call it when a recording or a transcript starts or ends.
  Future<void> look() async {
    if (model.run case final run? when recording()) {
      _waiting.add(run.folder); // again from the start once the recording is done
      final asked = run.folder != _writing;
      if (asked) _asked.add(run.folder);
      model.stop();
      if (asked) onWait?.call();
      return;
    }
    if (_writing != null || model.run != null || !_free) return;
    final folder = _waiting.where((f) => model.automatic || _asked.contains(f)).firstOrNull;
    if (folder == null) return;
    _writing = folder;
    _waiting.remove(folder);
    try {
      final meeting = await compute(_read, folder);
      if (meeting != null && !_free) {
        _waiting.add(folder);
        return;
      }
      if (meeting != null) {
        final error = await model.write(meeting);
        if (!_disposed && !_waiting.contains(folder)) onDone(meeting, error);
      }
      if (!_waiting.contains(folder)) _asked.remove(folder);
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
