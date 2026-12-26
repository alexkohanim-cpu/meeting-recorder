// Engine work in a background isolate, so the window stays responsive: transcribe, redo speakers,
// learn the names of one meeting, suggest names in all meetings, tidy all meetings, check who said what.
import 'dart:ffi';
import 'dart:io' show File;
import 'dart:isolate';
import 'package:ffi/ffi.dart';
import 'audio.dart';
import 'combine.dart';
import 'memory.dart';
import 'naming.dart';
import 'pipeline.dart';
import 'plain_error.dart';
import 'recognizer.dart';
import 'speakers.dart' as spk;
import 'transcript.dart';
import 'voice_check.dart';
import 'voices.dart' as voices;

class Progress {
  Progress(this.stage, this.fraction);
  final String stage;
  final double fraction;
}

enum JobKind { transcribe, respeak, learn, suggestAll, tidyAll, combine, checkVoices }

/// Run one job; returns null when done, or the error text. [found] gets lines like ('Sam', ...); after checkVoices the
/// number of short passages that moved.
Future<String?> runJob(JobKind kind, String target, String models,
    {String? second, // combine: the decoded second recording (decodeSecond) and its file name, tab-separated
    int people = 0,
    int threads = 6,
    void Function(Progress)? onProgress,
    void Function(String)? onFound,
    Future<void>? stop}) async {
  final port = ReceivePort();
  final done = ReceivePort();
  // The job's isolate is busy in the speech library and reads no messages, so "stop" is a number both
  // sides can see. Killing the isolate instead would leave its models (over 1 GB) in memory for good.
  final halt = calloc<Int32>();
  final ended = ReceivePort()
    ..first.then((_) => calloc.free(halt));
  await Isolate.spawn(_work, [kind.index, target, models, people, threads, port.sendPort, done.sendPort, second, voices.Places.overrides, halt.address],
      onError: done.sendPort, onExit: ended.sendPort);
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
  var over = false;
  stop?.then((_) {
    if (over) return;
    halt.value = 1;
    done.sendPort.send(['error', 'The system stopped the work before the end. Open the meeting and try again.']);
  });
  final result = await done.first;
  over = true;
  port.close();
  done.close();
  if (result is List && result.isNotEmpty && result.first == 'ok') return null;
  if (result is List && result.length > 1 && result.first == 'error') return '${result[1]}';
  return plainError(_unfinished(kind), StateError('the isolate ended')); // what it sent is a stack trace
}

String _unfinished(JobKind kind) => switch (kind) {
      JobKind.transcribe => 'The transcript was not finished. The recording is safe.',
      JobKind.combine => 'The second recording was not added.',
      JobKind.respeak => 'The speakers were not sorted out again.',
      JobKind.learn => 'The voices of this meeting were not learned.',
      JobKind.suggestAll => 'Not every meeting was searched for known voices.',
      JobKind.tidyAll => 'Not every meeting was tidied.',
      JobKind.checkVoices => 'Who said what was not checked.',
    };

const _noModels = 'The speech models are not all on this device. Press Download models at the top of the list, then try again.';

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
  final halt = Pointer<Int32>.fromAddress(args[9] as int);
  void report(String stage, double f) {
    if (halt.value != 0) throw StateError('Stopped.');
    progress.send([stage, f]);
  }

  // Meetings from before the voice library get their prints from the audio when needed.
  Future<voices.Prints> embed(String folder, List words, [void Function(double)? done]) async {
    final q = loadAudio16(folder);
    final ws = [for (final w in words) Word((w['t'] as num).toDouble(), (w['end'] as num).toDouble(), w['w'] as String)];
    final (x, _) = spk.embed(Levelled(q), ws, spk.voiceModelPath(models), threads: threads,
        progress: done == null ? null : (_, f) => done(f));
    return printsOf(spk.Speakers(const [], x, spk.spokenSpans(ws)));
  }

  try {
    await bindSherpa();
    switch (kind) {
      case JobKind.transcribe:
        final missing = missingModels(models);
        if (missing.isNotEmpty) throw PlainError(_noModels);
        report('Loading the speech model', 0);
        process(target, models, people: people, threads: threads, report: report);
      case JobKind.combine:
        final missing = missingModels(models);
        if (missing.isNotEmpty) throw PlainError(_noModels);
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
      case JobKind.checkVoices:
        const stage = 'Checking who said what';
        report(stage, 0);
        final moved = await checkVoices(target, report: report, embed: (folder, words) {
          if (!File(spk.voiceModelPath(models)).existsSync()) throw PlainError(_noModels);
          return embed(folder, words, (f) => report(stage, f * .95));
        });
        progress.send(['found', '${moved.stretches}']);
    }
    done.send(['ok']);
  } catch (e) {
    done.send(['error', plainError(_unfinished(kind), e)]);
  } finally {
    giveBackMemory();
  }
}
