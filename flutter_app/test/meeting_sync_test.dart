import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/library_index.dart';
import 'package:meeting_recorder/ui/library_welcome.dart';
import 'package:meeting_recorder/engine/voices.dart' show Places;
import 'package:meeting_recorder/sync/google_auth.dart';
import 'package:meeting_recorder/sync/google_drive.dart' show DriveException;
import 'package:meeting_recorder/ui/meeting_sync_dialog.dart';
import 'package:path/path.dart' as p;

import 'package:meeting_recorder/engine/library.dart' show scanLibrary, setTitle;
import 'package:meeting_recorder/engine/meeting_history.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/sync/meeting_sync_controller.dart';
import 'package:meeting_recorder/ui/summary_upkeep.dart';
import 'package:meeting_recorder/ui/settings.dart';
import 'package:meeting_recorder/engine/meeting_attachments.dart';
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/meeting_sync.dart';

class _Preferences implements Settings {
  final data = <String, dynamic>{'meeting_sync_google_account': 'synthetic'};
  @override
  T? get<T>(String key) => data[key] as T?;
  @override
  void set(String key, Object? value) => data[key] = value;
}

class _Cloud implements MeetingCloud {
  _Cloud(this.folder) {
    folder.createSync();
  }

  final Directory folder;
  bool failRevision = false;
  bool corruptDownload = false;
  String? unreadableKey;
  String? corruptKey;
  int uploads = 0;
  int manifestReads = 0;
  final uploadedKeys = <String>[];

  File _file(String key) => File(p.join(folder.path, key));

  @override
  Future<Set<String>> list() async =>
      folder.listSync().map((file) => p.basename(file.path)).toSet();

  @override
  Future<void> upload(String key, File source) async {
    if (failRevision && key.startsWith('revision-')) throw const FileSystemException('connection lost');
    uploads++;
    uploadedKeys.add(key);
    await source.copy(_file(key).path);
  }

  @override
  Future<void> download(String key, File destination, {required int maxBytes}) async {
    if (key.startsWith('revision-')) manifestReads++;
    if (key == unreadableKey) {
      await destination.writeAsString('partial');
      throw const FileSystemException('connection lost');
    }
    if (key == corruptKey) {
      await destination.writeAsString('wrong contents');
      return;
    }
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

  test('title and edited recap travel both ways without re-uploading audio', () async {
    final source = _meeting(a);
    _write(source, 'meeting.json', '{"finished":true}');
    _write(source, 'transcript.json', jsonEncode({'turns': [
      {'start': 0.0, 'end': 5.0, 'spk': 0, 'text': "Today's main topic is the sample inventory review."},
      {'start': 5.0, 'end': 9.0, 'spk': 1, 'text': 'We decided to count the inventory on Tuesday.'},
    ]}));
    final first = scanLibrary(a.path).single;
    final recap = generateMeetingNotes(first);
    expect(recap.suggestedTitle, isNotNull);
    saveMeetingNotes(first, recap);
    expect((await syncMeetings(a.path, cloud)).uploaded, 1);
    expect((await syncMeetings(b.path, cloud)).downloaded, 1);
    final remote = scanLibrary(b.path).single;
    expect(remote.title, recap.suggestedTitle);
    expect(readMeetingNotes(remote)!.toJson(), recap.toJson());
    final revised = recap.copyWith(personalNotes: 'Count in pairs');
    saveMeetingNotes(remote, revised);
    setTitle(remote, 'Warehouse planning');
    cloud.uploadedKeys.clear();
    expect((await syncMeetings(b.path, cloud)).uploaded, 1);
    expect(cloud.uploadedKeys.where((key) => key.startsWith('blob-')), hasLength(2));
    expect((await syncMeetings(a.path, cloud, protectReplacement: (_) => true)).deferred, 1);
    expect((await syncMeetings(a.path, cloud)).downloaded, 1);
    final updated = scanLibrary(a.path).single;
    expect(updated.title, 'Warehouse planning');
    expect(readMeetingNotes(updated)!.toJson(), revised.toJson());
    expect(readMeetingNotes(updated)!.isStale(updated), isFalse);
    expect((await syncMeetings(a.path, cloud)).uploaded, 0);
  });

  test('idle checks, downloads and a restart preserve the last actual upload', () async {
    final prefs = _Preferences();
    MeetingSyncController controller() => MeetingSyncController(
      a.path, prefs, (_) => false, (_) => false, () async {}, connect: (_) async => cloud,
    );
    _meeting(a);
    final sync = controller();
    await sync.syncNow();
    final sent = sync.activity.sent!;
    expect(sent.meetings, 1);
    await sync.syncNow();
    expect(sync.last!.uploaded, 0);
    expect(sync.activity.sent, same(sent));
    expect(sync.current, isTrue);
    await syncMeetings(b.path, cloud);
    setTitle(scanLibrary(b.path).single, 'Revised');
    await syncMeetings(b.path, cloud);
    await sync.syncNow();
    expect(sync.activity.received!.meetings, 1);
    expect(sync.activity.sent, same(sent));
    sync.dispose();
    final reopened = controller();
    addTearDown(reopened.dispose);
    expect(reopened.activity.sent!.at, sent.at);
    expect(reopened.activity.received!.meetings, 1);
    reopened.disable();
    reopened.soon();
    expect(reopened.pending, isFalse);
    expect(reopened.activity.sent, isNull);
    expect(prefs.data['meeting_sync_activity'], isNull);
  });

  test('the background summaries wait for what other devices wrote, so nobody gets a second copy', () async {
    final day = DateTime(2026, 2, 27);
    final source = Directory(p.join(a.path, '2026-02-27_090000'))..createSync();
    _write(source, 'meeting.json', '{"started":"2026-02-27T09:00:00"}');
    _write(source, 'transcript.json', jsonEncode({'names': {'0': 'Jordan Lee'}, 'turns': [
      {'start': 0.0, 'end': 5.0, 'spk': 0, 'text': 'I will send the garden budget on Friday.'},
    ]}));
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    // The first device gets the new version, and someone ticks a follow-up there.
    Future<int> refresh(Directory library, bool Function() idle) =>
        refreshQuickSummaries(scanLibrary(library.path), idle: idle, now: day);
    expect(await refresh(a, () => true), 1);
    final here = scanLibrary(a.path).single;
    setActionDone(here, readFollowUps(here).single.line.id, true);
    await syncMeetings(a.path, cloud);

    final sync = MeetingSyncController(b.path, _Preferences(), (_) => false, (_) => false,
        () async {}, connect: (_) async => cloud);
    addTearDown(sync.dispose);
    expect(await refresh(b, () => sync.caughtUp), 0);
    final checking = sync.syncNow();
    expect(sync.caughtUp, isFalse);
    await checking;
    expect(sync.caughtUp, isTrue);
    expect(await refresh(b, () => sync.caughtUp), 0, reason: 'it came with the sync');
    expect(sync.conflicts, 0);
    expect(readFollowUps(scanLibrary(b.path).single).single.done, isTrue);
    sync.disable();
    expect(sync.caughtUp, isTrue);
  });

  test('a meeting opened before the first sync takes what another device changed, not a second copy', () async {
    final source = Directory(p.join(a.path, '2026-02-27_090000'))..createSync();
    _write(source, 'meeting.json', '{"started":"2026-02-27T09:00:00"}');
    _write(source, 'transcript.json', jsonEncode({'names': {'0': 'Jordan Lee'}, 'turns': [
      {'start': 0.0, 'end': 5.0, 'spk': 0, 'text': 'I will send the garden budget on Friday.'},
    ]}));
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    // What MeetingSummary does when a meeting is opened.
    void open(Directory library, {bool automatic = true}) {
      final meeting = scanLibrary(library.path).single;
      putMeetingNotes(meeting, generateMeetingNotes(meeting, previous: readMeetingNotes(meeting)), automatic: automatic);
    }
    void tick(Directory library, bool done) {
      final here = scanLibrary(library.path).single;
      setActionDone(here, readFollowUps(here).single.line.id, done);
    }
    open(a);
    tick(a, true);
    await syncMeetings(a.path, cloud);
    open(b);
    // Still on the screen: nothing moves, and nothing is sent.
    var synced = await syncMeetings(b.path, cloud, protectReplacement: (_) => true);
    expect((synced.uploaded, synced.conflicts, synced.deferred > 0), (0, 0, true));
    expect(readMeetingNotes(scanLibrary(b.path).single)!.revision, quickSummaryRevision);
    synced = await syncMeetings(b.path, cloud);
    expect((synced.uploaded, synced.downloaded, synced.conflicts), (0, 1, 0));
    expect(readFollowUps(scanLibrary(b.path).single).single.done, isTrue);
    expect(_meetings(b).single.listSync().map((f) => p.basename(f.path)), isNot(contains(startsWith('.before-summary-'))));

    // Nothing newer elsewhere: the summary written here is sent like any other change.
    void older(Directory library) {
      final folder = _meetings(library).single;
      final metadata = readMeetingMetadata(folder.path)..remove('recorderNotes')..remove('recorderNotesBeside');
      _write(folder, 'meeting.json', jsonEncode(metadata));
    }
    older(a);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    open(b);
    synced = await syncMeetings(b.path, cloud);
    expect((synced.uploaded, synced.conflicts), (1, 0));
    await syncMeetings(a.path, cloud);

    // Something changed by hand here as well: both versions stay.
    older(a);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    open(a);
    tick(a, false);
    await syncMeetings(a.path, cloud);
    open(b);
    setTitle(scanLibrary(b.path).single, 'Named on the second device');
    synced = await syncMeetings(b.path, cloud);
    expect((synced.uploaded, synced.conflicts), (1, 1));
    expect(scanLibrary(b.path).map((m) => m.title), contains('Named on the second device'));
  });

  test('overlapping requests queue one follow-up and a failed manifest is not an upload', () async {
    final prefs = _Preferences();
    _meeting(a);
    final sync = MeetingSyncController(a.path, prefs, (_) => false, (_) => false,
        () async {}, connect: (_) async => cloud);
    addTearDown(sync.dispose);
    cloud.failRevision = true;
    final initial = sync.syncNow();
    await sync.syncNow();
    await sync.syncNow();
    await initial;
    expect(sync.pending, isTrue);
    expect(sync.needsAttention, isTrue);
    expect(sync.activity.sent, isNull);
    cloud.failRevision = false;
    await sync.syncNow();
    expect(sync.pending, isFalse);
    expect(sync.activity.sent!.meetings, 1);
    expect(sync.error, isNull);
  });

  test('a sync that cannot finish says why in plain words', () async {
    late Object problem;
    final sync = MeetingSyncController(a.path, _Preferences(), (_) => false, (_) => false,
        () async {}, connect: (_) async => throw problem);
    addTearDown(sync.dispose);
    Future<String?> say(Object error) async {
      problem = error;
      await sync.syncNow();
      return sync.error;
    }

    expect(await say(DriveException("Google Drive answered 403: The user's Drive storage quota has been exceeded.", 403)),
        'Not all meetings were synced. Your cloud storage is full. Free some space there, then try again.');
    expect(await say(DriveException('Google Drive answered 403: Request had insufficient authentication scopes.', 403)), noDriveAccess);
    expect(await say(const FormatException('Invalid meeting object key.')),
        'Not all meetings were synced. Check the internet, then press Sync now.');
    const changed = 'Google accounts changed. Start meeting sync again.';
    expect(await say(const FormatException(changed)), changed);
  });

  testWidgets('a quiet check shows transfer history on a narrow screen', (tester) async {
    tester.view.physicalSize = const Size(360, 660);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final prefs = _Preferences();
    final sync = MeetingSyncController(a.path, prefs, (_) => false, (_) => false,
        () async {}, connect: (_) async => cloud);
    addTearDown(sync.dispose);
    await tester.runAsync(() async {
      _meeting(a);
      await sync.syncNow();
      await sync.syncNow();
    });
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) =>
      Scaffold(body: TextButton(onPressed: () => showMeetingSync(context, sync), child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Up to date'), findsOneWidget);
    expect(find.text('Last upload · 1 meeting'), findsOneWidget);
    expect(find.textContaining('0 uploaded'), findsNothing);
    expect(find.textContaining('Last checked'), findsOneWidget);
    sync.soon();
    await tester.pump();
    expect(find.text('Sync queued'), findsOneWidget);
    sync.disable();
    await tester.pump();
    expect(find.textContaining('Last upload'), findsNothing);
  });

  test('a saved older title appears without a rewrite and stale previews stay out of search', () async {
    final folder = _meeting(a);
    _write(folder, 'transcript.json', jsonEncode({'turns': [
      {'start': 0.0, 'end': 5.0, 'spk': 0, 'text': "Today's main topic is the sample inventory review."},
      {'start': 5.0, 'end': 9.0, 'spk': 1, 'text': 'We decided to count the inventory on Tuesday.'},
    ]}));
    final notes = generateMeetingNotes(scanLibrary(a.path).single);
    _write(folder, 'meeting.json', jsonEncode({'recorderNotes': notes.toJson()}));
    final scan = LibraryIndex(a.path);
    await scan.refresh();
    expect(scan.meetings.single.title, notes.suggestedTitle);
    expect(scan.entries.single.preview!.text, contains('Tuesday'));
    expect(readMeetingMetadata(folder.path).containsKey('recapTitle'), isFalse);
    _write(folder, 'transcript.json', '{"title":"Manual","turns":[{"spk":0,"text":"Changed"}]}');
    expect(await scan.refresh(), isTrue);
    expect(scan.entries.single.preview, isNull);
    expect(scan.meetings.single.title, 'Manual');
  });

  test('another desktop window cannot switch the approved Drive account', () async {
    final before = Places.overrides;
    addTearDown(() => Places.useOverrides(before));
    Places.useOverrides([temp.path, temp.path]);
    _write(temp, 'google-drive.json', '{"email":"different-account"}');
    await expectLater(GoogleAuth.instance.token(approvedAccount: 'approved-account'), throwsFormatException);
  }, skip: Platform.isAndroid || Platform.isIOS);

  test('a replacement recap without a topic releases the previous automatic title', () {
    final source = _meeting(a);
    _write(source, 'meeting.json', '{"recapTitle":"Old agenda"}');
    _write(source, 'transcript.json', '{"turns":[]}');
    final first = scanLibrary(a.path).single;
    expect(first.title, 'Old agenda');
    saveMeetingNotes(first, generateMeetingNotes(first));
    expect(scanLibrary(a.path).single.title, startsWith('Meeting '));
    setTitle(first, 'Chosen by hand');
    saveMeetingNotes(first, generateMeetingNotes(first));
    expect(scanLibrary(a.path).single.title, 'Chosen by hand');
  });

  test('large audio hashes off the UI thread and only the committed revision counts', () async {
    final source = _meeting(a);
    final bytes = List<int>.filled(1024 * 1024 + 4, 19);
    File(p.join(source.path, 'audio.wav')).writeAsBytesSync(bytes);
    final counts = <int>[];
    await syncMeetings(a.path, cloud, onProgress: (progress) => counts.add(progress.uploaded));
    expect(counts, [1]);
    await syncMeetings(b.path, cloud);
    final restored = File(p.join(_meetings(b).single.path, 'audio.wav'));
    expect(restored.lengthSync(), bytes.length);
    expect(restored.readAsBytesSync().last, 19);
  });

  testWidgets('the empty desktop pane exposes import and opt-in sync in dark mode', (tester) async {
    var imports = 0, syncs = 0;
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: Scaffold(
      body: SizedBox(width: 360, height: 360, child: LibraryWelcome(
        empty: true, onImport: () => imports++, onSync: () => syncs++,
      )),
    )));
    await tester.tap(find.text('Transcribe a file'));
    await tester.tap(find.text('Sync meetings'));
    expect(imports, 1);
    expect(syncs, 1);
  });

  test('replays from verified objects and fetches only new or damaged manifests', () async {
    final source = _meeting(a);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    expect(cloud.manifestReads, 1);
    await syncMeetings(b.path, cloud);
    expect(cloud.manifestReads, 1);
    _write(source, 'transcript.md', 'New revision');
    await syncMeetings(a.path, cloud);
    expect(cloud.manifestReads, 1);
    await syncMeetings(b.path, cloud);
    expect(cloud.manifestReads, 2);
    expect(_transcript(_meetings(b).single), 'New revision');
    final cache = Directory(p.join(b.path, '.meeting-cloud-v1', 'manifests'));
    cache.listSync().whereType<File>().first.writeAsStringSync('bad');
    await syncMeetings(b.path, cloud);
    expect(cloud.manifestReads, 3);
    await syncMeetings(b.path, cloud);
    expect(cloud.manifestReads, 3);
  });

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

  test('attachments sync as separate blobs without changing the version 1 manifest', () async {
    final source = _meeting(a);
    final agenda = File(p.join(temp.path, 'agenda.txt'))..writeAsStringSync('Synthetic meeting agenda');
    final attached = await addMeetingAttachment(source.path, agenda, displayName: 'agenda.txt');
    final key = 'blob-${attached.hash}';
    final upload = await syncMeetings(a.path, cloud);
    expect(upload.uploaded, 1);
    expect(upload.attachmentsUploaded, 1);
    final manifest = cloud.uploadedKeys.singleWhere((name) => name.startsWith('revision-'));
    expect(cloud.uploadedKeys.indexOf(key), lessThan(cloud.uploadedKeys.indexOf(manifest)));
    final revision = jsonDecode(File(p.join(cloud.folder.path, manifest)).readAsStringSync()) as Map;
    expect(revision['version'], 1);
    expect((revision['files'] as Map).keys, unorderedEquals([
      'meeting.json', 'audio.wav', 'transcript.json', 'transcript.md',
    ]));

    // A partial attachment must not stop the transcript from opening.
    cloud.unreadableKey = key;
    final first = await syncMeetings(b.path, cloud);
    final received = _meetings(b).single;
    expect(first.downloaded, 1);
    expect(first.attachmentsPending, 1);
    expect(_transcript(received), 'Synthetic transcript');
    expect(meetingAttachmentFile(received.path, attached).existsSync(), isFalse);

    // The existing revision receipt suppresses audio downloads, not attachments.
    cloud.unreadableKey = null;
    cloud.corruptKey = key;
    final corrupt = await syncMeetings(b.path, cloud);
    expect(corrupt.attachmentsUnverified, 1);
    expect(corrupt.attachmentsPending, 0);
    expect(meetingAttachmentFile(received.path, attached).existsSync(), isFalse);
    cloud.corruptKey = null;
    final retry = await syncMeetings(b.path, cloud);
    expect(retry.downloaded, 0);
    expect(retry.attachmentsDownloaded, 1);
    expect(retry.attachmentsPending, 0);
    expect(meetingAttachmentFile(received.path, attached).readAsStringSync(), 'Synthetic meeting agenda');
    expect((await syncMeetings(b.path, cloud)).attachmentsDownloaded, 0);

    // A transcript-only edit on another client can replace the meeting folder.
    _write(source, 'transcript.md', 'Revision after attaching the agenda');
    expect((await syncMeetings(a.path, cloud)).uploaded, 1);
    final edited = await syncMeetings(b.path, cloud);
    expect(edited.downloaded, 1);
    expect(edited.attachmentsDownloaded, 0);
    expect(_transcript(received), 'Revision after attaching the agenda');
    expect(meetingAttachmentFile(received.path, attached).readAsStringSync(), 'Synthetic meeting agenda');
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
    _write(source, 'meeting.json', '{"recapTitle":"Supply review"}');
    _write(source, 'transcript.json', '{}');
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    _write(source, 'transcript.md', 'Edit on device A');
    _write(_meetings(b).single, 'transcript.md', 'Edit on device B');
    await syncMeetings(a.path, cloud);
    expect((await syncMeetings(b.path, cloud)).conflicts, 1);
    expect((await syncMeetings(a.path, cloud)).conflicts, 1);
    for (final library in [a, b]) {
      expect(scanLibrary(library.path).map((m) => m.title), everyElement('Supply review'));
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
