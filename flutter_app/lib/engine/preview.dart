// capture.preview: rough running text while recording, one line each time someone pauses, with the
// speaker's name when the voice library clearly knows the voice (voices.LiveNames). Runs in its own
// isolate so it can never slow the recording down; if it fails, the recording carries on.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;
import 'audio.dart';
import 'recognizer.dart';
import 'speakers.dart' show voiceModelPath;
import 'voices.dart' as voices;

class PreviewLine {
  PreviewLine(this.text, this.name);
  final String text;
  final String? name;
}

class LivePreview {
  LivePreview._(this._iso, this._to, this._from);
  final Isolate _iso;
  final SendPort _to;
  final ReceivePort _from;

  /// null when the speech models or the voice-activity model are not on this device.
  static Future<LivePreview?> start(String models, void Function(PreviewLine) show) async {
    if (missingModels(models).isNotEmpty || !File(p.join(models, 'silero_vad.onnx')).existsSync()) return null;
    final from = ReceivePort();
    final ready = Completer<SendPort>();
    from.listen((m) {
      if (m is SendPort) {
        ready.complete(m);
      } else if (m is List) {
        show(PreviewLine(m[0] as String, m[1] as String?));
      }
    });
    final iso = await Isolate.spawn(_run, [models, from.sendPort, voices.Places.overrides]);
    return LivePreview._(iso, await ready.future, from);
  }

  /// 16-bit little-endian samples as recorded.
  void add(Uint8List pcm) => _to.send(TransferableTypedData.fromList([pcm]));

  void stop() {
    _to.send(null);
    Future.delayed(const Duration(seconds: 2), () {
      _iso.kill();
      _from.close();
    });
  }
}

Future<void> _run(List args) async {
  final models = args[0] as String, out = args[1] as SendPort;
  voices.Places.useOverrides(args[2] as List<String?>);
  final inbox = ReceivePort();
  out.send(inbox.sendPort);
  try {
    await bindSherpa();
    final vad = so.VoiceActivityDetector(
      config: so.VadModelConfig(
        sileroVad: so.SileroVadModelConfig(
            model: p.join(models, 'silero_vad.onnx'), minSilenceDuration: 0.5, maxSpeechDuration: 15),
        sampleRate: rate,
        debug: false,
      ),
      bufferSizeInSeconds: 60,
    );
    final rec = Recognizer(models, threads: 2);
    voices.LiveNames? names;
    so.SpeakerEmbeddingExtractor? ex;
    try {
      final n = voices.LiveNames();
      if (n.isNotEmpty && File(voiceModelPath(models)).existsSync()) {
        names = n;
        ex = so.SpeakerEmbeddingExtractor(
            config: so.SpeakerEmbeddingExtractorConfig(model: voiceModelPath(models), numThreads: 2, debug: false));
      }
    } catch (_) {} // a name is a bonus; never stop the preview for it
    var pending = Float32List(0);
    await for (final m in inbox) {
      if (m == null) break;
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
      while (!vad.isEmpty()) {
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
    }
  } catch (e) {
    out.send(['[live preview stopped: $e. Recording continues.]', null]);
  }
}
