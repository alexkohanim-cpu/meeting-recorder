// capture.preview: rough running text while recording, one line each time someone pauses, with the
// speaker's name when the voice library clearly knows the voice (voices.LiveNames). Runs in its own
// isolate so it can never slow the recording down; if it fails, the recording carries on.
import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;
import 'audio.dart';
import 'memory.dart';
import 'recognizer.dart';
import 'speakers.dart' show voiceModelPath;
import 'voices.dart' as voices;

class PreviewLine {
  PreviewLine(this.text, this.name);
  final String text;
  final String? name;
}

class LivePreview {
  LivePreview._(this._to, this._progress, this._halt);
  final SendPort _to;
  final _Progress _progress;
  final Pointer<Int32> _halt; // 1 = stop now; both sides see it, also while speech is still queued
  int _sent = 0; // samples handed over
  bool _skipping = false, _stopped = false;

  /// On a slow or busy device the preview may fall this far behind; then it leaves some speech out
  /// instead of queueing the rest of the meeting in memory. The recording itself has everything.
  static const mostBehind = 30 * rate;

  /// null when the speech models or the voice-activity model are not on this device.
  static Future<LivePreview?> start(String models, void Function(PreviewLine) show) async {
    if (missingModels(models).isNotEmpty || !File(p.join(models, 'silero_vad.onnx')).existsSync()) return null;
    final from = ReceivePort();
    final ready = Completer<SendPort>();
    final progress = _Progress(), halt = calloc<Int32>();
    progress.freed.future.then((_) {
      from.close();
      calloc.free(halt);
    });
    from.listen((m) {
      if (m is SendPort) {
        ready.complete(m);
      } else if (m is int) {
        progress.done = m;
      } else if (m == true) {
        progress.freed.complete();
      } else if (m is List) {
        show(PreviewLine(m[0] as String, m[1] as String?));
      }
    });
    await Isolate.spawn(_run, [models, from.sendPort, voices.Places.overrides, halt.address]);
    return LivePreview._(await ready.future, progress, halt);
  }

  /// 16-bit little-endian samples as recorded.
  void add(Uint8List pcm) {
    if (_stopped) return;
    final behind = _sent - _progress.done;
    if (behind > mostBehind) {
      _skipping = true;
    } else if (behind < mostBehind ~/ 3) {
      _skipping = false;
    }
    if (_skipping) return;
    _sent += pcm.length ~/ 2;
    _to.send(TransferableTypedData.fromList([pcm]));
  }

  /// End the preview; completes when its speech models are out of memory (over 1 GB). It is asked to
  /// stop, never killed: the models belong to the native library, and killing the isolate left a copy
  /// behind with each recording until the app was closed. A slow device gets on with it after 20 s,
  /// and the models still go when the sentence being read is done.
  Future<void> stop() async {
    if (!_stopped) {
      _stopped = true;
      if (!_progress.freed.isCompleted) _halt.value = 1;
      _to.send(null);
    }
    await _progress.freed.future.timeout(const Duration(seconds: 20), onTimeout: () {});
  }
}

class _Progress {
  int done = 0; // samples worked through
  final freed = Completer<void>();
}

Future<void> _run(List args) async {
  final models = args[0] as String, out = args[1] as SendPort;
  voices.Places.useOverrides(args[2] as List<String?>);
  final halt = Pointer<Int32>.fromAddress(args[3] as int);
  final inbox = ReceivePort();
  out.send(inbox.sendPort);
  so.VoiceActivityDetector? vad;
  Recognizer? rec;
  so.SpeakerEmbeddingExtractor? ex;
  try {
    await bindSherpa();
    vad = so.VoiceActivityDetector(
      config: so.VadModelConfig(
        sileroVad: so.SileroVadModelConfig(
            model: p.join(models, 'silero_vad.onnx'), minSilenceDuration: 0.5, maxSpeechDuration: 15),
        sampleRate: rate,
        debug: false,
      ),
      bufferSizeInSeconds: 60,
    );
    rec = Recognizer(models, threads: 2);
    voices.LiveNames? names;
    try {
      final n = voices.LiveNames();
      if (n.isNotEmpty && File(voiceModelPath(models)).existsSync()) {
        names = n;
        ex = so.SpeakerEmbeddingExtractor(
            config: so.SpeakerEmbeddingExtractorConfig(model: voiceModelPath(models), numThreads: 2, debug: false));
      }
    } catch (_) {} // a name is a bonus; never stop the preview for it
    var pending = Float32List(0);
    var done = 0;
    await for (final m in inbox) {
      if (m == null || halt.value != 0) break;
      final bytes = (m as TransferableTypedData).materialize().asUint8List();
      final d = ByteData.sublistView(bytes);
      final x = Float32List(bytes.length ~/ 2);
      for (var i = 0; i < x.length; i++) {
        x[i] = d.getInt16(i * 2, Endian.little) / 32768;
      }
      pending = Float32List.fromList([...pending, ...x]);
      var at = 0;
      while (pending.length - at >= 512) {
        vad.acceptWaveform(Float32List.sublistView(pending, at, at + 512));
        at += 512;
      }
      pending = Float32List.fromList(Float32List.sublistView(pending, at));
      while (!vad.isEmpty() && halt.value == 0) {
        final speech = vad.front().samples;
        vad.pop();
        final text = rec.text(speech);
        if (text.isEmpty) continue;
        String? who;
        if (names != null && ex != null) {
          try {
            final lifted = normalize(speech);
            final piece = lifted.length > rate * 19 ? Float32List.sublistView(lifted, 0, rate * 19) : lifted;
            final st = ex.createStream();
            st.acceptWaveform(samples: piece, sampleRate: rate);
            st.inputFinished();
            final v = ex.compute(st);
            st.free();
            who = names.name([for (final f in v) f.toDouble()], speech.length / rate);
          } catch (_) {}
        }
        out.send([text, who]);
      }
      done += x.length;
      out.send(done);
    }
  } catch (e) {
    out.send(['[live preview stopped: $e. Recording continues.]', null]);
  } finally {
    vad?.free();
    rec?.free();
    ex?.free();
    giveBackMemory();
    out.send(true);
    inbox.close(); // the last port: the isolate ends by itself
  }
}
