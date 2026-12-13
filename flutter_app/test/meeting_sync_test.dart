import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:meeting_recorder/engine/library.dart' show scanLibrary;
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/meeting_sync.dart';

class _Cloud implements MeetingCloud {
  _Cloud(this.folder) {
    folder.createSync();
  }

  final Directory folder;
  bool failRevision = false;
  bool corruptDownload = false;
  int uploads = 0;

  File _file(String key) => File(p.join(folder.path, key));

  @override
  Future<Set<String>> list() async =>
      folder.listSync().map((file) => p.basename(file.path)).toSet();

  @override
  Future<void> upload(String key, File source) async {
    if (failRevision && key.startsWith('revision-')) throw const FileSystemException('connection lost');
    uploads++;
    await source.copy(_file(key).path);
  }

  @override
  Future<void> download(String key, File destination, {required int maxBytes}) async {
    if (corruptDownload && key.startsWith('blob-')) {
      await destination.writeAsBytes([255]);
    } else {
      final source = _file(key);
      if (await source.length() > maxBytes) throw const FormatException('too long');
      await source.copy(destination.path);
    }
  }
}

const _folder = '2026-01-02_030405';

void _write(Directory dir, String file, String text) =>
    File(p.join(dir.path, file)).writeAsStringSync(text);

Directory _meeting(Directory library) {
  final dir = Directory(p.join(library.path, _folder))..createSync();
  File(p.join(dir.path, 'audio.wav')).writeAsBytesSync(List.generate(2048, (i) => i % 256));
  _write(dir, 'meeting.json', jsonEncode({'finished': true, 'title': 'Synthetic session'}));
  _write(dir, 'transcript.json', '{"title": "Synthetic transcript"}');
  _write(dir, 'transcript.md', 'Synthetic transcript');
  _write(dir, 'voiceprints.npz', 'local only');
  return dir;
}

List<Directory> _meetings(Directory library) => library
    .listSync()
    .whereType<Directory>()
    .where((entry) => !p.basename(entry.path).startsWith('.'))
    .toList();

String _transcript(Directory meeting) => File(p.join(meeting.path, 'transcript.md')).readAsStringSync();

void main() {
  late Directory temp, a, b;
  late _Cloud cloud;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('synthetic-meeting-sync-');
    a = Directory(p.join(temp.path, 'a'))..createSync();
    b = Directory(p.join(temp.path, 'b'))..createSync();
    cloud = _Cloud(Directory(p.join(temp.path, 'cloud')));
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test('a second device opens a complete meeting, and replay sends no more objects', () async {
    final source = _meeting(a);
    expect((await syncMeetings(a.path, cloud)).uploaded, 1);
    expect((await syncMeetings(b.path, cloud)).downloaded, 1);
    final received = _meetings(b).single;
    expect(scanLibrary(b.path).single.title, 'Synthetic transcript');
    expect(_transcript(received), _transcript(source));
    expect(File(p.join(received.path, 'audio.wav')).readAsBytesSync(),
        File(p.join(source.path, 'audio.wav')).readAsBytesSync());
    expect(File(p.join(received.path, 'voiceprints.npz')).existsSync(), isFalse);
    final uploads = cloud.uploads;
    expect((await syncMeetings(b.path, cloud)).downloaded, 0);
    expect(cloud.uploads, uploads);
  });

  test('two independently copied identical meetings link without duplicate rows', () async {
    _meeting(a);
    _meeting(b);
    expect((await syncMeetings(a.path, cloud)).uploaded, 1);
    final result = await syncMeetings(b.path, cloud);
    expect(result.uploaded, 0);
    expect(result.downloaded, 0);
    expect(_meetings(b), hasLength(1));
  });

  test('features sync in version 1 metadata without changing the meeting folder', () async {
    final source = _meeting(a);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    final notes = {'overview': 'Reviewed a fictional agenda'};
    final bookmark = {'seconds': 14, 'label': 'Decision'};
    writeMeetingMetadataValue(source.path, 'recorderNotes', notes);
    writeMeetingMetadataValue(source.path, 'recorderBookmarks', [bookmark]);
    writeMeetingMetadataValue(source.path, 'recorderHistory', {'series': 'Demo series'});
    expect((await syncMeetings(a.path, cloud)).uploaded, 1);
    expect((await syncMeetings(b.path, cloud)).downloaded, 1);
    final received = _meetings(b).single;
    expect(p.basename(received.path), _folder);
    expect(readMeetingMetadata(received.path), {
      'finished': true,
      'title': 'Synthetic session',
      'recorderNotes': notes,
      'recorderBookmarks': [bookmark],
      'recorderHistory': {'series': 'Demo series'},
    });
    expect(_transcript(received), 'Synthetic transcript');
  });

  test('malformed meeting metadata is kept when an edit cannot be saved', () {
    final source = _meeting(a);
    _write(source, 'meeting.json', 'interrupted');
    expect(() => writeMeetingMetadataValue(source.path, 'recorderNotes', {}), throwsFormatException);
    expect(File(p.join(source.path, 'meeting.json')).readAsStringSync(), 'interrupted');
  });

  test('an interrupted identity write does not permanently block sync', () async {
    final source = _meeting(a);
    _write(source, '.meeting-cloud.json.partial', 'incomplete marker');
    expect((await syncMeetings(a.path, cloud)).uploaded, 1);
  });

  test('transcript edits arrive on another device and preserve the prior local folder', () async {
    final source = _meeting(a);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    final copy = _meetings(b).single;
    _write(copy, 'transcript.md', 'Edited transcript');
    final oldCount = cloud.uploads;
    await syncMeetings(b.path, cloud);
    // Recording and unchanged metadata blobs are reused. Send one edit blob and one manifest.
    expect(cloud.uploads - oldCount, 2);
    expect((await syncMeetings(a.path, cloud, protectReplacement: (_) => true)).deferred, 1);
    expect(_transcript(source), 'Synthetic transcript');
    expect((await syncMeetings(a.path, cloud)).downloaded, 1);
    expect(_meetings(a), hasLength(1));
    expect(_transcript(source), 'Edited transcript');
    final archive = Directory(p.join(a.path, '.meeting-cloud-v1', 'previous-versions'))
        .listSync(recursive: true).whereType<File>();
    expect(archive.where((file) => p.basename(file.path) == 'voiceprints.npz'), hasLength(1));
  });

  test('simultaneous offline edits keep both versions on both devices', () async {
    final source = _meeting(a);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    _write(source, 'transcript.md', 'Edit on device A');
    _write(_meetings(b).single, 'transcript.md', 'Edit on device B');
    await syncMeetings(a.path, cloud);
    expect((await syncMeetings(b.path, cloud)).conflicts, 1);
    expect((await syncMeetings(a.path, cloud)).conflicts, 1);
    for (final library in [a, b]) {
      expect(_meetings(library).map(_transcript), unorderedEquals(['Edit on device A', 'Edit on device B']));
      expect((await syncMeetings(library.path, cloud)).downloaded, 0);
    }
  });

  test('an upload interruption or corrupt download cannot publish a partial meeting', () async {
    _meeting(a);
    cloud.failRevision = true;
    await expectLater(syncMeetings(a.path, cloud), throwsA(isA<FileSystemException>()));
    expect((await syncMeetings(b.path, cloud)).downloaded, 0);
    cloud.failRevision = false;
    expect((await syncMeetings(a.path, cloud)).uploaded, 1);
    cloud.corruptDownload = true;
    await expectLater(syncMeetings(b.path, cloud), throwsFormatException);
    expect(_meetings(b), isEmpty);
    cloud.corruptDownload = false;
    expect((await syncMeetings(b.path, cloud)).downloaded, 1);
  });

  test('recording in progress is never captured or uploaded', () async {
    final source = _meeting(a);
    _write(source, 'meeting.json', '{"finished":false}');
    expect((await syncMeetings(a.path, cloud)).deferred, 1);
    expect(cloud.uploads, 0);
  });

  test('an interrupted local replacement restores the previous folder', () async {
    final source = _meeting(a);
    final swap = Directory(p.join(a.path, '.meeting-cloud-v1', 'swap'))..createSync(recursive: true);
    _write(swap, 'target', _folder);
    source.renameSync(p.join(swap.path, 'previous'));
    await recoverMeetingSync(a.path);
    expect(_transcript(source), 'Synthetic transcript');
    expect(swap.existsSync(), isFalse);
  });
}
