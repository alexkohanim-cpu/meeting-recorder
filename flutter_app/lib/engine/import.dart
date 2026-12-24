// engine.import_file in Dart: a recording made somewhere else (a Pixel Recorder download, an .m4a or
// .mp3, a .zip holding one) becomes a meeting folder with audio.wav, then transcribes like any other.
//
// Decoding: ffmpeg when the computer has it (the same libraries as the Python app's PyAV, so the
// samples are bit-identical), else GStreamer on Linux, else the system's own decoder through
// [NativeDecode] (AVFoundation on macOS and the iPad, Media Foundation on Windows). The last two
// resample differently, so their words can differ slightly from the Python app's on the same file.
import 'dart:convert';
import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'plain_error.dart';
import 'wav_writer.dart';

/// What "Transcribe a file…" accepts (engine.audio_in's list, plus what the desktop picker offers).
const audioExtensions = ['m4a', 'mp3', 'wav', 'flac', 'ogg', 'opus', 'aac', 'wma', 'webm', 'mp4', 'mkv', '3gp', 'amr'];
const importExtensions = [...audioExtensions, 'zip'];

/// Decode [source] into raw 16 kHz mono 16-bit little-endian samples at [rawOut].
typedef NativeDecode = Future<void> Function(String source, String rawOut);

/// engine.meeting_time: a date like "Oct 19 at 09-32" in the file name, else the file's time.
DateTime meetingTime(String path, {DateTime? saved}) {
  saved ??= File(path).lastModifiedSync();
  final found = RegExp(r'\b([A-Z][a-z]{2}) (\d{1,2}) at (\d{1,2})[-:.](\d{2})\b').firstMatch(p.basenameWithoutExtension(path));
  if (found != null) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final month = months.indexOf(found[1]!) + 1;
    final day = int.parse(found[2]!), hour = int.parse(found[3]!), minute = int.parse(found[4]!);
    for (final year in [saved.year, saved.year - 1]) {
      if (month == 0 || hour > 23 || minute > 59 || day < 1) continue; // strptime refuses these
      final named = DateTime(year, month, day, hour, minute);
      if (named.day != day) continue; // Feb 30 and the like
      if (!named.isAfter(saved.add(const Duration(days: 2)))) return named; // the file cannot be older than its meeting
    }
  }
  return saved;
}

/// datetime.isoformat() for a time with whole seconds, as meeting.json holds it.
String isoSeconds(DateTime d) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}T${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
}

/// The folder name engine.import_file gives: the import's own time, then the file's name.
String importFolderName(String source, DateTime now) {
  String two(int n) => n.toString().padLeft(2, '0');
  final stamp = '${now.year}-${two(now.month)}-${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}';
  final slug = p.basenameWithoutExtension(source).replaceAll(RegExp(r'[^\p{L}\p{N}\p{M}_-]+', unicode: true), '-');
  return '${stamp}_${String.fromCharCodes(slug.runes.take(40))}';
}

/// engine.audio_in: a phone recorder's .zip download holds the recording next to its own transcript;
/// the biggest audio file inside is the recording.
String audioIn(String path, String work, {String name = 'source'}) {
  if (p.extension(path).toLowerCase() != '.zip') return path;
  final input = InputFileStream(path);
  try {
    final zip = ZipDecoder().decodeStream(input);
    final audio = [
      for (final f in zip.files)
        if (f.isFile && audioExtensions.contains(p.extension(f.name).toLowerCase().replaceFirst('.', ''))) f
    ];
    if (audio.isEmpty) throw PlainError('${p.basename(path)} has no recording in it. Choose a file with sound.');
    audio.sort((a, b) => b.size.compareTo(a.size));
    final target = p.join(work, '$name${p.extension(audio.first.name).toLowerCase()}');
    final out = OutputFileStream(target);
    audio.first.writeContent(out);
    out.closeSync();
    return target;
  } finally {
    input.closeSync();
  }
}

/// Is [tool] on this computer? (`ffmpeg -version`, `gst-launch-1.0 --version`)
Future<bool> _has(String tool) async {
  try {
    return (await Process.run(tool, [tool == 'ffmpeg' ? '-version' : '--version'])).exitCode == 0;
  } catch (_) {
    return false;
  }
}

Future<void> _run(String tool, List<String> args) async {
  final r = await Process.run(tool, args);
  if (r.exitCode != 0) {
    if ('${r.stderr}'.contains('No space left')) throw const FileSystemException('decoding', null, OSError('', 28));
    throw StateError('$tool could not read the recording');
  }
}

/// Any audio or video file as raw 16 kHz mono 16-bit samples at [rawOut] (engine.decode_audio).
/// MEETING_DECODER=ffmpeg|gstreamer|system picks one (the tests check each platform's own).
Future<String> decodeAudio(String source, String rawOut, {NativeDecode? native}) async {
  final only = Platform.environment['MEETING_DECODER'];
  if (only == 'system') {
    if (native == null) throw StateError('MEETING_DECODER=system, but there is no system decoder here.');
    await native(source, rawOut);
    return 'system';
  }
  if (only != 'gstreamer' && !Platform.isIOS && await _has('ffmpeg')) {
    await _run('ffmpeg', ['-v', 'error', '-nostdin', '-i', source, '-vn', '-ac', '1', '-ar', '16000', '-f', 's16le', '-y', rawOut]);
    return 'ffmpeg';
  }
  if (only != 'ffmpeg' && Platform.isLinux && await _has('gst-launch-1.0')) {
    String quoted(String s) => '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
    await _run('gst-launch-1.0', [
      '-q', 'filesrc', 'location=${quoted(source)}', '!', 'decodebin', '!', 'audioconvert', '!', 'audioresample', '!',
      'audio/x-raw,format=S16LE,rate=16000,channels=1', '!', 'filesink', 'location=${quoted(rawOut)}'
    ]);
    return 'GStreamer';
  }
  if (native != null && !Platform.isLinux) {
    await native(source, rawOut);
    return 'system';
  }
  throw PlainError(Platform.isLinux
      ? 'To open ${p.extension(source)} files, install ffmpeg (Mint: sudo apt install ffmpeg; Fedora: sudo dnf install ffmpeg-free).'
      : 'This device cannot open ${p.extension(source)} files. Save the recording as .m4a, .mp3 or .wav, then add it again.');
}

/// engine.import_file: make the meeting folder in [notes] and return it. The work happens in
/// notes/.importing/ so the list never shows a half-written meeting; the folder appears whole.
Future<String> importRecording(String source, String notes, {NativeDecode? native, DateTime? now, void Function(String)? onDecoder}) async {
  final name = importFolderName(source, now ?? DateTime.now());
  final staging = Directory(p.join(notes, '.importing'));
  final work = Directory(p.join(staging.path, name));
  final folder = p.join(notes, name);
  if (Directory(folder).existsSync()) throw StateError('$name is already in the notes folder.');
  work.createSync(recursive: true);
  try {
    final audio = audioIn(source, work.path);
    final raw = p.join(work.path, 'audio.raw');
    final decoder = await decodeAudio(audio, raw, native: native); // not inside ?.call(): skipped when null
    onDecoder?.call(decoder);
    if (audio != source) File(audio).deleteSync();
    final rawFile = File(raw);
    final bytes = rawFile.lengthSync() & ~1;
    if (bytes == 0) throw PlainError('${p.basename(source)} has no sound in it. Choose another recording.');
    final wav = File(p.join(work.path, 'audio.wav'));
    final sink = wav.openWrite()..add(WavWriter.header(bytes, 16000));
    await sink.addStream(rawFile.openRead(0, bytes));
    await sink.close();
    rawFile.deleteSync();
    final saved = File(source).lastModifiedSync();
    wav.setLastModifiedSync(saved); // shutil.copystat
    File(p.join(work.path, 'meeting.json'))
        .writeAsStringSync(jsonEncode({'started': isoSeconds(meetingTime(source, saved: saved))}));
    work.renameSync(folder);
  } catch (_) {
    try {
      work.deleteSync(recursive: true);
    } catch (_) {}
    rethrow;
  } finally {
    try {
      if (staging.listSync().isEmpty) staging.deleteSync();
    } catch (_) {}
  }
  return folder;
}
