// Import a recording the way "Transcribe a file…" does, into a scratch notes folder, and print the
// meeting folder, the decoder and the sample count; compare its audio.wav with engine.decode_audio:
//   dart run tool/import_check.dart "<file>" <scratch-notes>
//   python -c "import engine; ..." (see the meeting-recorder session notes)
import 'dart:io';
import 'package:meeting_recorder/engine/audio.dart';
import 'package:meeting_recorder/engine/import.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  var decoder = '';
  final folder = await importRecording(args[0], args[1], onDecoder: (d) => decoder = d);
  final wav = readWav(p.join(folder, 'audio.wav'));
  stdout.writeln('$folder\t$decoder\t${wav.samples.length}\t${File(p.join(folder, 'meeting.json')).readAsStringSync()}');
}
