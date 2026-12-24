// Meetings waiting for the chosen model's summary after their transcript.
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../engine/library.dart';
import 'summary_model.dart';

Meeting? _read(String folder) => readMeeting(Directory(folder));

/// A model needs most of the computer: it writes when nothing is being recorded or transcribed, and
/// makes way for a recording.
class SummaryQueue {
  SummaryQueue({required this.model, required this.recording, required this.transcribing, required this.onDone}) {
    model.addListener(look);
  }
  final SummaryModel model;
  final bool Function() recording, transcribing;

  /// One was finished; [error] says what went wrong.
  final void Function(Meeting meeting, String? error) onDone;

  final _waiting = <String>{}; // folders
  String? _writing;
  bool _disposed = false;

  void add(String folder) {
    if (model.automatic) _waiting.add(folder);
  }

  bool get _free => !_disposed && !recording() && !transcribing();

  /// Start the next one if it can; call it when a recording or a transcript starts or ends.
  Future<void> look() async {
    final now = _writing;
    if (now != null) {
      if (recording() && model.run?.folder == now) {
        _waiting.add(now); // again from the start once the recording is done
        model.stop();
      }
      return;
    }
    if (_waiting.isEmpty || !model.automatic || model.run != null || !_free) return;
    final folder = _writing = _waiting.first;
    _waiting.remove(folder);
    Meeting? meeting;
    try {
      meeting = await compute(_read, folder);
      if (meeting != null && !_free) {
        _waiting.add(folder);
        return;
      }
      if (meeting != null) {
        final error = await model.write(meeting);
        if (!_disposed && !_waiting.contains(folder)) onDone(meeting, error);
      }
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
