// The computer's own sound (the other side of a Teams or Zoom call): on Linux the default output's
// monitor through parecord, following the output when it changes. Other systems: not yet (null).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

class ComputerSound {
  ComputerSound._(this._process, this.stream);
  final Process _process;
  final Stream<Uint8List> stream;

  static bool get supported => Platform.isLinux;

  /// Start capturing, or null where this computer cannot record its own sound.
  static Future<ComputerSound?> start() async {
    if (!supported) return null;
    try {
      // MEETING_COMPUTER_SOUND names another source (integration_test/online_call_test.dart).
      final device = Platform.environment['MEETING_COMPUTER_SOUND'] ?? '@DEFAULT_MONITOR@';
      final proc = await Process.start('parecord', [
        '--device=$device', '--raw', '--format=s16le', '--rate=16000', '--channels=1', '--latency-msec=100',
        '--client-name=Meeting Recorder', '--stream-name=Computer sound'
      ]);
      proc.stderr.drain<void>();
      return ComputerSound._(proc, proc.stdout.map((c) => c is Uint8List ? c : Uint8List.fromList(c)));
    } catch (_) {
      return null;
    }
  }

  void stop() => _process.kill(ProcessSignal.sigint);
}
