// Which local language model writes summaries, if any. The app's own quick summary needs none.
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
