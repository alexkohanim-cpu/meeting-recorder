// Engine work in a background isolate, so the window stays responsive: transcribe, redo speakers,
// learn the names of one meeting, suggest names in all meetings, tidy all meetings.
import 'dart:isolate';
import 'audio.dart';
import 'combine.dart';
import 'naming.dart';
import 'pipeline.dart';
import 'recognizer.dart';
import 'speakers.dart' as spk;
import 'transcript.dart';
import 'voices.dart' as voices;

class Progress {
  Progress(this.stage, this.fraction);
  final String stage;
  final double fraction;
}

enum JobKind { transcribe, respeak, learn, suggestAll, tidyAll, combine }

/// Run one job; returns null when done, or the error text. [found] gets lines like ('Sam', ...).
Future<String?> runJob(JobKind kind, String target, String models,
    {String? second, // combine: the decoded second recording (decodeSecond) and its file name, tab-separated
    int people = 0,
    int threads = 6,
    void Function(Progress)? onProgress,
    void Function(String)? onFound,
    Future<void>? stop}) async {
  final port = ReceivePort();
  final done = ReceivePort();
  final iso = await Isolate.spawn(_work, [kind.index, target, models, people, threads, port.sendPort, done.sendPort, second, voices.Places.overrides],
      onError: done.sendPort);
  port.listen((m) {
    final l = m as List;
    if (l[0] == 'found') {
      onFound?.call(l[1] as String);
    } else {
      onProgress?.call(Progress(l[0] as String, (l[1] as num).toDouble()));
    }
  });
  // [stop] completes when the job must end early (iPadOS ended its background task): nothing is
  // saved for an unfinished transcription, so the meeting stays Unfinished to resume later.
  stop?.then((_) => done.sendPort.send(['error', 'iPadOS stopped the work before the end. Open the meeting and try again.']));
  final result = await done.first;
  port.close();
  done.close();
  iso.kill();
  if (result is List && result.isNotEmpty && result.first == 'ok') return null;
  return result is List && result.length > 1 ? '${result[1]}' : '$result';
}

/// Kept for the first screens: transcribe one meeting folder.
Future<String?> transcribe(String folder, String audioPath, String models, int threads, void Function(Progress) onProgress,
        {int people = 0}) =>
    runJob(JobKind.transcribe, folder, models, people: people, threads: threads, onProgress: onProgress);

Future<void> _work(List args) async {
  final kind = JobKind.values[args[0] as int];
  final target = args[1] as String, models = args[2] as String;
  final people = args[3] as int, threads = args[4] as int;
  final progress = args[5] as SendPort, done = args[6] as SendPort;
  final second = args[7] as String?;
  voices.Places.useOverrides(args[8] as List<String?>);
  void report(String stage, double f) => progress.send([stage, f]);
  // Meetings from before the voice library get their prints from the audio when needed.
  Future<voices.Prints> embed(String folder, List words) async {
    final q = loadAudio16(folder);
    final ws = [for (final w in words) Word((w['t'] as num).toDouble(), (w['end'] as num).toDouble(), w['w'] as String)];
    final (x, spans) = spk.embed(normalize(toFloat(q)), ws, spk.voiceModelPath(models), threads: threads);
    return printsOf(spk.Speakers(const [], x, spans));
  }

  try {
    await bindSherpa();
    switch (kind) {
      case JobKind.transcribe:
        final missing = missingModels(models);
        if (missing.isNotEmpty) throw StateError('The speech model is missing: ${missing.join(', ')} in $models');
        report('Loading the speech model', 0);
        process(target, models, people: people, threads: threads, report: report);
      case JobKind.combine:
        final missing = missingModels(models);
        if (missing.isNotEmpty) throw StateError('The speech model is missing: ${missing.join(', ')} in $models');
        final [raw, name] = second!.split('\t');
        combineMeeting(target, raw, name, models, people: people, threads: threads, report: report);
      case JobKind.respeak:
        report('Telling speakers apart', 0);
        respeak(target, models, people: people, threads: threads, report: report);
      case JobKind.learn:
        final learned = await learnMeeting(target, embed: embed);
        for (final name in learned) {
          progress.send(['found', name]);
        }
      case JobKind.suggestAll:
        final folders = transcribedMeetings(target);
        for (var i = 0; i < folders.length; i++) {
          report('Finding known voices', i / folders.length);
          try {
            final added = await suggestMeeting(folders[i], embed: embed);
            for (final name in added ?? const <String>[]) {
              progress.send(['found', '${folders[i]}\t$name']);
            }
          } catch (e) {
            progress.send(['found', '${folders[i]}\t!$e']);
          }
        }
      case JobKind.tidyAll:
        final folders = transcribedMeetings(target);
        for (var i = 0; i < folders.length; i++) {
          report('Tidying short bits', i / folders.length);
          final moved = tidyMeeting(folders[i]);
          if (moved > 0) progress.send(['found', '${folders[i]}\t$moved']);
        }
    }
    done.send(['ok']);
  } catch (e) {
    done.send(['error', '$e']);
  }
}
