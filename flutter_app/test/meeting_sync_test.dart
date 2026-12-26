import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/bookmarks.dart';
import 'package:meeting_recorder/engine/file_hash.dart';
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

  /// What happens on this device while a file is on its way.
  Future<void> Function(String key)? meanwhile;

  File _file(String key) => File(p.join(folder.path, key));

  @override
  Future<Set<String>> list() async =>
      folder.listSync().map((file) => p.basename(file.path)).toSet();

  @override
  Future<void> upload(String key, File source) async {
    if (failRevision && key.startsWith('revision-')) throw const FileSystemException('connection lost');
    await meanwhile?.call(key);
    uploads++;
    uploadedKeys.add(key);
    await source.copy(_file(key).path);
  }

  @override
  Future<void> download(String key, File destination, {required int maxBytes}) async {
    if (key.startsWith('revision-')) manifestReads++;
    await meanwhile?.call(key);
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

/// A meeting the app can write a quick summary of. Recordings by the older desktop app have no meeting.json.
Directory _talk(Directory library, {String name = '2026-02-27_090000', bool metadata = true}) {
  final dir = Directory(p.join(library.path, name))..createSync();
  if (metadata) _write(dir, 'meeting.json', '{"started":"2026-02-27T09:00:00"}');
  _write(dir, 'transcript.json', jsonEncode({'names': {'0': 'Jordan Lee'}, 'turns': [
    {'start': 0.0, 'end': 5.0, 'spk': 0, 'text': 'I will send the garden budget on Friday.'},
  ]}));
  return dir;
}

/// What MeetingSummary does when a meeting is opened: the app writes the summary by itself.
void _open(Directory library, {MeetingNotesTemplate template = MeetingNotesTemplate.general}) {
  for (final meeting in scanLibrary(library.path)) {
    putMeetingNotes(meeting, generateMeetingNotes(meeting, template: template, previous: readMeetingNotes(meeting)),
        automatic: true);
  }
}

void _tick(Directory library, bool done) {
  final here = scanLibrary(library.path).single;
  setActionDone(here, readFollowUps(here).single.line.id, done);
}

List<String> _undoCopies(Directory meeting) => [
      for (final file in meeting.listSync())
        if (p.basename(file.path).startsWith('.before-summary-')) p.basename(file.path),
    ];

Directory _workspace(Directory library) => Directory(p.join(library.path, '.meeting-cloud-v1'));

/// Every file with this name on the device, also in the folders sync keeps to itself.
List<String> _everywhere(Directory library, String name) => [
      for (final file in library.listSync(recursive: true, followLinks: false))
        if (p.basename(file.path) == name) p.relative(file.path, from: library.path),
    ];

List<int> _bytes(Directory meeting, [String name = 'audio.wav']) => File(p.join(meeting.path, name)).readAsBytesSync();

/// What an earlier version of the app left on this device when a change replaced a meeting: the whole folder.
Directory _left(Directory library, String slot, List<int> sound, {String meeting = _folder}) {
  final dir = Directory(p.join(_workspace(library).path, 'previous-versions', 'previous-$slot', meeting))
    ..createSync(recursive: true);
  File(p.join(dir.path, 'audio.wav')).writeAsBytesSync(sound);
  _write(dir, 'transcript.md', 'Earlier transcript');
  return dir;
}

bool _hasSound(Directory meeting) => File(p.join(meeting.path, 'audio.wav')).existsSync();

final _isRoot = !Platform.isWindows && '${Process.runSync('id', ['-u']).stdout}'.trim() == '0';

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
    _talk(a);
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
    _talk(a);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    _open(a);
    _tick(a, true);
    await syncMeetings(a.path, cloud);
    _open(b);
    // Still on the screen: nothing moves, and nothing is sent.
    var synced = await syncMeetings(b.path, cloud, protectReplacement: (_) => true);
    expect((synced.uploaded, synced.conflicts, synced.deferred > 0), (0, 0, true));
    expect(readMeetingNotes(scanLibrary(b.path).single)!.revision, quickSummaryRevision);
    synced = await syncMeetings(b.path, cloud);
    expect((synced.uploaded, synced.downloaded, synced.conflicts), (0, 1, 0));
    expect(readFollowUps(scanLibrary(b.path).single).single.done, isTrue);
    expect(_undoCopies(_meetings(b).single), isEmpty);

    // Something changed by hand here as well: both versions stay.
    void older(Directory library) {
      final folder = _meetings(library).single;
      final metadata = readMeetingMetadata(folder.path)..remove('recorderNotes')..remove('recorderNotesBeside');
      _write(folder, 'meeting.json', jsonEncode(metadata));
    }
    older(a);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    _open(a);
    _tick(a, false);
    await syncMeetings(a.path, cloud);
    _open(b);
    setTitle(scanLibrary(b.path).single, 'Named on the second device');
    synced = await syncMeetings(b.path, cloud);
    expect((synced.uploaded, synced.conflicts), (1, 1));
    expect(scanLibrary(b.path).map((m) => m.title), contains('Named on the second device'));
  });

  test('a summary the app wrote by itself is not sent, and goes along with what someone does next', () async {
    _talk(a);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    final meeting = _meetings(b).single, sent = cloud.uploads;
    _open(b);
    final sync = MeetingSyncController(b.path, _Preferences(), (_) => false, (_) => true, // still on the screen
        () async {}, connect: (_) async => cloud);
    addTearDown(sync.dispose);
    await sync.syncNow();
    expect((sync.last!.uploaded, sync.last!.deferred, sync.last!.conflicts), (0, 0, 0));
    expect(sync.status, 'Up to date');
    expect(sync.activity.sent, isNull);
    // The app writes it again, as after its next update: still nothing to send, and one copy to go back to.
    _open(b, template: MeetingNotesTemplate.training);
    expect((await syncMeetings(b.path, cloud)).uploaded, 0);
    expect(_undoCopies(meeting), hasLength(1));
    expect(cloud.uploads, sent);

    _tick(b, true);
    expect((await syncMeetings(b.path, cloud)).uploaded, 1);
    expect(_undoCopies(meeting), isEmpty);
    expect((await syncMeetings(a.path, cloud)).downloaded, 1);
    final there = scanLibrary(a.path).single;
    expect(readMeetingNotes(there)!.revision, quickSummaryRevision);
    expect(readFollowUps(there).single.done, isTrue);
  });

  test('a summary by a language model is sent, because a phone cannot write one', () async {
    _talk(a);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    _open(b);
    final meeting = scanLibrary(b.path).single, quick = readMeetingNotes(meeting)!;
    putMeetingNotes(meeting, MeetingNotes(
      sourceDigest: quick.sourceDigest, template: quick.template, excerpts: quick.excerpts,
      overview: 'The garden budget is on its way.', model: 'a-model', revision: quickSummaryRevision,
    ));
    expect((await syncMeetings(b.path, cloud)).uploaded, 1);
    expect(_undoCopies(_meetings(b).single), isEmpty);
    expect((await syncMeetings(a.path, cloud)).downloaded, 1);
    expect(readMeetingNotes(scanLibrary(a.path).single)!.overview, 'The garden budget is on its way.');
  });

  test('the quick summary someone chose instead of a language model\'s is sent, and stays', () async {
    _talk(a);
    _open(a);
    final meeting = scanLibrary(a.path).single, quick = readMeetingNotes(meeting)!;
    putMeetingNotes(meeting, MeetingNotes(
      sourceDigest: quick.sourceDigest, template: quick.template, excerpts: quick.excerpts,
      overview: 'The garden budget is on its way.', model: 'a-model', revision: quickSummaryRevision,
    ));
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    _open(b); // "Use the quick summary"
    expect(readMeetingNotes(scanLibrary(b.path).single)!.model, isNull);
    expect((await syncMeetings(b.path, cloud)).uploaded, 1);
    expect((await syncMeetings(a.path, cloud)).downloaded, 1);
    expect(readMeetingNotes(scanLibrary(a.path).single)!.model, isNull);
  });

  test('a recording by the older desktop app: its first summary is not sent, and a change elsewhere replaces it', () async {
    _talk(a, metadata: false);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    _open(b);
    var synced = await syncMeetings(b.path, cloud);
    expect((synced.uploaded, synced.deferred), (0, 0));
    setTitle(scanLibrary(a.path).single, 'Garden planning');
    await syncMeetings(a.path, cloud);
    synced = await syncMeetings(b.path, cloud);
    expect((synced.uploaded, synced.downloaded, synced.conflicts), (0, 1, 0));
    expect(scanLibrary(b.path).single.title, 'Garden planning');
    _open(b);
    _tick(b, true);
    expect((await syncMeetings(b.path, cloud)).uploaded, 1);
    await syncMeetings(a.path, cloud);
    expect(readFollowUps(scanLibrary(a.path).single).single.done, isTrue);
  });

  test('a note typed here is sent, also when there was no room for the copy made before the summary', () async {
    _talk(a, metadata: false);
    await syncMeetings(a.path, cloud);
    final meeting = _meetings(a).single;
    addMeetingBookmark(meeting.path, 2, note: 'Ask about the seeds');
    _open(a);
    _write(meeting, _undoCopies(meeting).single, ''); // what a full disk leaves
    expect((await syncMeetings(a.path, cloud)).uploaded, 1);
    await syncMeetings(b.path, cloud);
    expect(readMeetingBookmarks(_meetings(b).single.path).single.note, 'Ask about the seeds');
  });

  test('a summary the app writes while a sync runs does not turn a received change into a second copy', () async {
    _talk(a);
    _talk(a, name: '2026-02-28_090000');
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    for (final meeting in scanLibrary(a.path)) {
      setTitle(meeting, 'Garden planning');
    }
    await syncMeetings(a.path, cloud);
    cloud.meanwhile = (key) async {
      if (!key.startsWith('blob-')) return;
      cloud.meanwhile = null;
      _open(b); // someone looks at both meetings while the first change is on its way
    };
    final during = await syncMeetings(b.path, cloud);
    expect((during.conflicts, during.deferred), (0, 2));
    final after = await syncMeetings(b.path, cloud);
    expect((after.uploaded, after.downloaded, after.conflicts), (0, 2, 0));
    expect(scanLibrary(b.path).map((m) => m.title), ['Garden planning', 'Garden planning']);
  });

  test('the copy to go back to is of the version the devices share, not of an earlier one', () async {
    _talk(a);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    _open(a);
    _open(b);
    // An older version of the app on the first device sends every summary, and leaves the copy it does not know.
    final copy = File(p.join(_meetings(a).single.path, _undoCopies(_meetings(a).single).single));
    final aside = copy.renameSync(p.join(temp.path, 'aside'));
    expect((await syncMeetings(a.path, cloud)).uploaded, 1);
    aside.renameSync(copy.path);
    if (!Platform.isWindows) {
      void allow(bool all) => Process.runSync('chmod', [all ? '755' : '555', copy.parent.path]);
      addTearDown(() => allow(true));
      allow(false);
      expect((await syncMeetings(a.path, cloud)).uploaded, 0); // it cannot be deleted now: no reason to stop
      allow(true);
    }
    for (final library in [a, b]) {
      expect((await syncMeetings(library.path, cloud)).uploaded, 0);
      expect(_undoCopies(_meetings(library).single), isEmpty);
      _open(library, template: MeetingNotesTemplate.training);
      expect((await syncMeetings(library.path, cloud)).uploaded, 0);
    }
  });

  test('a meeting put back from a backup keeps the summary the app writes for it', () async {
    _talk(a);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    final meeting = _meetings(b).single;
    final backup = {for (final file in meeting.listSync().whereType<File>()) p.basename(file.path): file.readAsBytesSync()};
    setTitle(scanLibrary(a.path).single, 'Garden planning');
    await syncMeetings(a.path, cloud);
    expect((await syncMeetings(b.path, cloud)).downloaded, 1);
    meeting.deleteSync(recursive: true);
    meeting.createSync();
    backup.forEach((name, bytes) => File(p.join(meeting.path, name)).writeAsBytesSync(bytes));
    _open(b);
    final synced = await syncMeetings(b.path, cloud);
    expect((synced.uploaded, synced.deferred), (0, 0));
    expect(readMeetingNotes(scanLibrary(b.path).single)!.revision, quickSummaryRevision);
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

  test('however often a meeting changes elsewhere, its recording is on this device once', () async {
    final source = _meeting(a);
    const more = ['audio.flac', 'mic.pcm', 'computer.pcm', 'second.wav'];
    for (final name in more) {
      _write(source, name, 'Synthetic sound in $name');
    }
    _write(source, 'second.flac', 'The older desktop app keeps this one, and sync does not know it');
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    for (final text in ['First edit', 'Second edit', 'Third edit']) {
      _write(_meetings(b).single, 'transcript.md', text);
      await syncMeetings(b.path, cloud);
      expect((await syncMeetings(a.path, cloud)).downloaded, 1);
    }
    expect(_transcript(source), 'Third edit');
    for (final name in ['audio.wav', ...more]) {
      expect(_everywhere(a, name), [p.join(_folder, name)]);
      expect(_bytes(source, name), _bytes(_meetings(b).single, name));
    }
    // What was here before stays: the texts, and what only this device had.
    expect(_everywhere(a, 'transcript.md'), hasLength(4));
    expect(_everywhere(a, 'voiceprints.npz'), hasLength(1));
    expect(_everywhere(a, 'second.flac'), hasLength(1));
  });

  test('a received change makes its room again before the next one arrives', () async {
    for (final name in ['2026-02-27_090000', '2026-02-28_090000']) {
      _write(_talk(a, name: name), 'audio.wav', 'Synthetic sound');
    }
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    for (final meeting in scanLibrary(a.path)) {
      setTitle(meeting, 'Garden planning');
    }
    await syncMeetings(a.path, cloud);
    cloud.meanwhile = (_) async =>
        expect(_everywhere(b, 'audio.wav').where((path) => path.contains('previous-versions')), isEmpty);
    expect((await syncMeetings(b.path, cloud)).downloaded, 2);
  });

  test('two recordings are the same only when every byte is, to the end', () async {
    final one = File(p.join(temp.path, 'one')), other = File(p.join(temp.path, 'other'));
    const block = 1 << 20; // they are read in blocks of this size
    for (final length in [1, block - 1, block, block + 1, 2 * block]) {
      final bytes = List.generate(length, (i) => i % 251);
      one.writeAsBytesSync(bytes);
      other.writeAsBytesSync(bytes);
      expect(await sameBytes(one.path, other.path), isTrue);
      other.writeAsBytesSync([...bytes, 0]);
      expect((await sameBytes(one.path, other.path), await sameBytes(other.path, one.path)), (false, false));
      other.writeAsBytesSync(bytes..[length - 1] ^= 1);
      expect(await sameBytes(one.path, other.path), isFalse);
    }
  });

  test('a recording that differs in one byte stays when a change replaces it', () async {
    final source = _meeting(a), before = _bytes(source);
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    final after = _bytes(_meetings(b).single)..[1000] ^= 1;
    File(p.join(_meetings(b).single.path, 'audio.wav')).writeAsBytesSync(after);
    await syncMeetings(b.path, cloud);
    expect((await syncMeetings(a.path, cloud)).downloaded, 1);
    expect(_bytes(source), after);
    final kept = _everywhere(a, 'audio.wav').where((path) => path.startsWith('.')).single;
    expect(File(p.join(a.path, kept)).readAsBytesSync(), before);
  });

  test('two devices end up with the same library, and the next sync reads no recording', () async {
    final source = _talk(a), time = DateTime(2026, 2, 27, 10);
    for (final name in ['audio.wav', 'computer.pcm']) {
      _write(source, name, 'Synthetic sound in $name');
    }
    await syncMeetings(a.path, cloud);
    await syncMeetings(b.path, cloud);
    for (final (from, to, title) in [(a, b, 'Garden'), (b, a, 'Garden planning'), (a, b, 'Garden plan'), (b, a, 'Beds')]) {
      _open(to); // the app writes its summary there; a name is given here
      setTitle(scanLibrary(from.path).single, title);
      expect((await syncMeetings(from.path, cloud)).uploaded, 1);
      final received = await syncMeetings(to.path, cloud);
      expect((received.uploaded, received.downloaded, received.conflicts), (0, 1, 0));
    }
    _open(a);
    _open(b);
    // As files are some seconds later: one written a moment ago is always read again.
    void age(Directory library) {
      for (final file in library.listSync(recursive: true).whereType<File>()) {
        file.setLastModifiedSync(time);
      }
    }

    final sent = cloud.uploads;
    final libraries = <Map<String, List<int>>>[];
    for (final library in [a, b]) {
      age(library);
      await syncMeetings(library.path, cloud);
      final meeting = _meetings(library).single;
      libraries.add({
        for (final file in meeting.listSync().whereType<File>()) p.basename(file.path): file.readAsBytesSync(),
      });
      for (final name in ['audio.wav', 'computer.pcm']) {
        expect(_everywhere(library, name), [p.join(p.basename(meeting.path), name)]);
        if (!Platform.isWindows) Process.runSync('chmod', ['000', p.join(meeting.path, name)]); // cannot be read now
      }
      final idle = await syncMeetings(library.path, cloud);
      expect((idle.uploaded, idle.downloaded, idle.deferred, idle.conflicts), (0, 0, 0, 0));
    }
    expect(libraries.first, libraries.last);
    expect(cloud.uploads, sent);
  });

  test('versions 0.3 and 0.4 can read what is sent, and what they send arrives', () async {
    final source = _meeting(a);
    const files = [
      'meeting.json', 'audio.wav', 'audio.flac', 'mic.pcm', 'computer.pcm', 'second.wav', 'transcript.json', 'transcript.md',
    ];
    for (final name in files.sublist(2, 6)) {
      _write(source, name, 'Synthetic sound in $name');
    }
    await syncMeetings(a.path, cloud);
    // They write the manifest again from what they read, in this order, and compare its checksum.
    String name(String kind, String text) => '$kind-${sha256.convert(utf8.encode(text))}';
    final key = cloud.uploadedKeys.last, text = File(p.join(cloud.folder.path, key)).readAsStringSync();
    final sent = jsonDecode(text) as Map<String, dynamic>;
    expect(key, name('revision', text));
    expect(sent.keys, ['version', 'id', 'folder', 'parent', 'files']);
    expect((sent['version'], sent['folder'], sent['parent']), (1, _folder, null));
    expect((sent['files'] as Map).keys, files);
    expect([for (final file in (sent['files'] as Map).values) ...(file as Map).keys], [for (final _ in files) ...['sha256', 'bytes']]);

    const edited = 'Edited with version 0.4';
    _write(cloud.folder, name('blob', edited), edited);
    sent['parent'] = key.substring('revision-'.length);
    sent['files']['transcript.md'] = {'sha256': name('blob', edited).substring(5), 'bytes': edited.length};
    _write(cloud.folder, name('revision', jsonEncode(sent)), jsonEncode(sent));
    final received = await syncMeetings(a.path, cloud);
    expect((received.uploaded, received.downloaded, received.conflicts), (0, 1, 0));
    expect(_transcript(source), edited);
  });

  test('recordings that earlier versions stored again go little by little, and nothing else does', () async {
    final source = _meeting(a), sound = _bytes(source);
    final again = [for (final slot in ['1', '2', '3']) _left(a, slot, sound)];
    final other = _left(a, 'other', [...sound]..[1000] ^= 1);
    final longer = _left(a, 'longer', [...sound, 0]);
    final deleted = _left(a, 'deleted', sound, meeting: '2026-01-03_030405'); // the only copy on this device
    int left() => again.where(_hasSound).length;

    // Not while the meeting is recorded, transcribed or on the screen, nor while anything is being recorded.
    _write(source, 'meeting.json', '{"finished":false}');
    await syncMeetings(a.path, cloud);
    _write(source, 'meeting.json', '{"finished":true}');
    await syncMeetings(a.path, cloud, blocked: (_) => true);
    await syncMeetings(a.path, cloud, protectReplacement: (folder) => folder == p.join(a.path, _folder));
    var recording = false;
    final sync = MeetingSyncController(a.path, _Preferences(), (_) => false, (_) => false, () async {},
        connect: (_) async {
          recording = true;
          return cloud;
        }, hold: () => recording);
    addTearDown(sync.dispose);
    await sync.syncNow();
    expect(sync.error, isNull);
    expect(left(), 3);

    // One folder at a time when there is no time for more; the next sync goes on.
    await syncMeetings(a.path, cloud, tidyFor: Duration.zero);
    expect(left(), greaterThanOrEqualTo(2));
    for (var i = 0; i < 3; i++) {
      await syncMeetings(a.path, cloud, tidyFor: Duration.zero);
    }
    expect(left(), 0);
    for (final (folder, kept) in [(other, [...sound]..[1000] ^= 1), (longer, [...sound, 0]), (deleted, sound)]) {
      expect(_bytes(folder), kept);
    }
    for (final folder in [...again, other, longer, deleted]) {
      expect(_transcript(folder), 'Earlier transcript');
    }
    expect(_bytes(source), sound);
  });

  test('a transfer that fails, for want of room perhaps, still makes room here', () async {
    final again = _left(a, '1', _bytes(_meeting(a)));
    cloud.failRevision = true;
    await expectLater(syncMeetings(a.path, cloud), throwsA(isA<FileSystemException>()));
    expect(_hasSound(again), isFalse);
  });

  test('sound that was found different is not read again until it changes', () async {
    final sound = _bytes(_meeting(a)), time = DateTime(2026, 2, 27);
    final other = _left(a, 'other', [...sound]..[1000] ^= 1);
    final file = File(p.join(other.path, 'audio.wav'))..setLastModifiedSync(time);
    await syncMeetings(a.path, cloud);
    expect(_hasSound(other), isTrue);
    // The same bytes now, under the same size and time: only a look inside would tell.
    file
      ..writeAsBytesSync(sound)
      ..setLastModifiedSync(time);
    await syncMeetings(a.path, cloud);
    expect(_hasSound(other), isTrue);
    file.setLastModifiedSync(time.add(const Duration(minutes: 1)));
    await syncMeetings(a.path, cloud);
    expect(_hasSound(other), isFalse);
  });

  test('sound stays when the one in the meeting is written while the two are compared', () async {
    final source = _meeting(a), again = _left(a, '1', _bytes(source));
    await syncMeetings(a.path, cloud, protectReplacement: (folder) {
      // Asked right before the reading starts.
      Future(() => File(p.join(folder, 'audio.wav')).setLastModifiedSync(DateTime(2026, 2, 27)));
      return false;
    });
    expect(_hasSound(again), isTrue);
    await syncMeetings(a.path, cloud);
    expect(_hasSound(again), isFalse);
  });

  test('sound that cannot be read or deleted stays, and the sync goes on', () async {
    final source = _meeting(a), sound = _bytes(source);
    final closed = _left(a, 'closed', sound), fixed = _left(a, 'fixed', sound), fine = _left(a, 'fine', sound);
    void allow(bool all) {
      Process.runSync('chmod', [all ? '644' : '000', p.join(closed.path, 'audio.wav')]);
      Process.runSync('chmod', [all ? '755' : '555', fixed.path]);
    }

    allow(false);
    addTearDown(() => allow(true));
    // There is no room to remember what was compared, either.
    final memory = Directory(p.join(_workspace(a).path, 'previous-versions.json.partial'))..createSync();
    final synced = await syncMeetings(a.path, cloud);
    expect((synced.uploaded, synced.deferred), (1, 0));
    expect((_hasSound(closed), _hasSound(fixed), _hasSound(fine)), (true, true, false));
    memory.deleteSync();
    await syncMeetings(a.path, cloud);
    allow(true);
    // Not again on the same day: it would read hours of sound at every sync.
    await syncMeetings(a.path, cloud);
    expect((_hasSound(closed), _hasSound(fixed)), (true, true));
    final remembered = File(p.join(_workspace(a).path, 'previous-versions.json'));
    final today = DateTime.now().toIso8601String().substring(0, 10);
    remembered.writeAsStringSync(remembered.readAsStringSync().replaceAll(today, '2026-01-02'));
    await syncMeetings(a.path, cloud);
    expect((_hasSound(closed), _hasSound(fixed)), (false, false));
    expect(_bytes(source), sound);
  }, skip: Platform.isWindows || _isRoot); // a folder nobody may write in: root still may

  test('links are left alone, wherever they are', () async {
    final source = _meeting(a), sound = _bytes(source), own = p.join(source.path, 'audio.wav');
    await syncMeetings(a.path, cloud);
    final elsewhere = Directory(p.join(temp.path, 'elsewhere', _folder))..createSync(recursive: true);
    File(p.join(elsewhere.path, 'audio.wav')).writeAsBytesSync(sound);
    final slots = p.join(_workspace(a).path, 'previous-versions');
    // To the same sound elsewhere: a recording, a slot, the folder in a slot, and a whole meeting.
    final file = _left(a, 'file', sound);
    File(p.join(file.path, 'audio.wav')).deleteSync();
    Link(p.join(file.path, 'audio.wav')).createSync(p.join(elsewhere.path, 'audio.wav'));
    Link(p.join(slots, 'previous-link')).createSync(elsewhere.parent.path);
    Directory(p.join(slots, 'previous-inner')).createSync();
    Link(p.join(slots, 'previous-inner', _folder)).createSync(elsewhere.path);
    Link(p.join(a.path, '2026-01-04_030405')).createSync(elsewhere.path);
    final other = _left(a, 'meeting', sound, meeting: '2026-01-04_030405');
    // One file under two names is stored once already.
    final twice = _left(a, 'twice', sound);
    File(p.join(twice.path, 'audio.wav')).deleteSync();
    Process.runSync('ln', [own, twice.path]);
    await syncMeetings(a.path, cloud);
    expect([elsewhere, file, other, twice].map(_hasSound), everyElement(isTrue));

    // The meeting plays a file that is really in an earlier version's folder.
    final real = _left(a, 'real', sound);
    File(own).deleteSync();
    Link(own).createSync(p.join(real.path, 'audio.wav'));
    await syncMeetings(a.path, cloud);
    expect(_hasSound(real), isTrue);

    // The whole folder of earlier versions, moved away by hand.
    Link(own).deleteSync();
    File(own).writeAsBytesSync(sound);
    final moved = Directory(slots).renameSync(p.join(temp.path, 'moved'));
    Link(slots).createSync(moved.path);
    await syncMeetings(a.path, cloud);
    expect(File(p.join(moved.path, 'previous-real', _folder, 'audio.wav')).existsSync(), isTrue);
  }, skip: Platform.isWindows ? 'Links there need a special permission.' : false);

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

  test('a received meeting that loses a file on the way does not come without its recording', () async {
    _meeting(a);
    await syncMeetings(a.path, cloud);
    final c = Directory(p.join(temp.path, 'c'))..createSync();
    await syncMeetings(b.path, cloud);
    setTitle(scanLibrary(a.path).single, 'Garden planning');
    await syncMeetings(a.path, cloud);
    for (final library in [b, c]) {
      // The lock does not reach a second computer when a program like OneDrive keeps the library the same on
      // both. It takes the files of this transfer for leftovers, and they go here too, one after another.
      cloud.meanwhile = (key) async {
        for (final path in _everywhere(library, 'audio.wav')) {
          if (path.contains('transfer-')) File(p.join(library.path, path)).deleteSync();
        }
      };
      final during = await syncMeetings(library.path, cloud);
      cloud.meanwhile = null;
      expect((during.downloaded, during.deferred), (0, 1));
      expect(_meetings(library).every(_hasSound), isTrue);
      expect((await syncMeetings(library.path, cloud)).downloaded, 1);
      final received = _meetings(library).single;
      expect(_bytes(received), _bytes(_meetings(a).single));
      expect(scanLibrary(library.path).single.title, 'Garden planning');
    }
    expect((await syncMeetings(b.path, cloud)).uploaded, 0);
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

  // Where a phone can stop the app while a received meeting takes the place of the one that is here.
  for (final (step, name) in [
    'before anything moved',
    'with the workplace made',
    'with the name written down',
    'between the two moves',
    'after both moves',
    'with the old folder about to be put away',
    'with the old folder put away',
  ].indexed) {
    test('a sync stopped $name loses nothing and leaves nothing behind', () async {
      final source = _meeting(a), sound = _bytes(source);
      await syncMeetings(a.path, cloud);
      await syncMeetings(b.path, cloud);
      final there = _meetings(b).single;
      _write(there, 'transcript.md', 'Edited transcript');
      await syncMeetings(b.path, cloud);
      final work = _workspace(a);
      final stage = Directory(p.join(work.path, 'transfer-stopped', 'download-1'))..createSync(recursive: true);
      for (final file in there.listSync().whereType<File>()) {
        file.copySync(p.join(stage.path, p.basename(file.path)));
      }
      _write(stage.parent, 'blob', 'A copy on its way to the cloud');
      final swap = Directory(p.join(work.path, 'swap')), old = p.join(swap.path, 'previous');
      if (step > 0) swap.createSync();
      if (step > 1) _write(swap, 'target', _folder);
      if (step > 2) source.renameSync(old);
      if (step > 3) stage.renameSync(source.path);
      if (step > 4) Directory(p.join(work.path, 'previous-versions', 'previous-1')).createSync(recursive: true);
      if (step > 5) Directory(old).renameSync(p.join(work.path, 'previous-versions', 'previous-1', _folder));

      cloud.meanwhile = (_) async => expect(stage.parent.existsSync(), isFalse); // room, before anything arrives
      final synced = await syncMeetings(a.path, cloud);
      expect((synced.downloaded, synced.uploaded, synced.conflicts), (step > 3 ? 0 : 1, 0, 0));
      expect(_meetings(a), hasLength(1));
      expect(_transcript(source), 'Edited transcript');
      expect(_bytes(source), sound);
      expect(_everywhere(a, 'audio.wav'), [p.join(_folder, 'audio.wav')]);
      expect(_everywhere(a, 'voiceprints.npz'), hasLength(1)); // only this device had it
      expect(work.listSync().map((e) => p.basename(e.path)), isNot(contains(anyOf('swap', startsWith('transfer-')))));
    });
  }

  test('clearing up after a stopped sync never leaves the workplace', () async {
    final source = _meeting(a);
    final work = _workspace(a)..createSync();
    final stopped = Directory(p.join(work.path, 'transfer-stopped'))..createSync();
    Link(p.join(stopped.path, 'folder')).createSync(source.path);
    Link(p.join(stopped.path, 'file')).createSync(p.join(source.path, 'audio.wav'));
    final link = Link(p.join(work.path, 'transfer-link'))..createSync(source.path);
    final note = File(p.join(work.path, 'transfer-note'))..writeAsStringSync('Not a folder');
    await recoverMeetingSync(a.path);
    expect(stopped.existsSync(), isFalse);
    expect((link.existsSync(), note.existsSync()), (true, true));
    expect(source.listSync(), hasLength(5));
  }, skip: Platform.isWindows ? 'Links there need a special permission.' : false);

  test('files that cannot be removed after a transfer do not fail the sync, and go with the next one', () async {
    _meeting(a);
    List<String> held() => _everywhere(a, 'held');
    void allow(bool all) {
      for (final file in held()) {
        Process.runSync('chmod', [all ? '755' : '555', p.dirname(p.join(a.path, file))]);
      }
    }

    cloud.meanwhile = (_) async {
      cloud.meanwhile = null;
      final transfer = _workspace(a).listSync().singleWhere((e) => p.basename(e.path).startsWith('transfer-'));
      _write(Directory(p.join(transfer.path, 'folder'))..createSync(), 'held', 'In use by another program');
      allow(false);
      addTearDown(() => allow(true));
    };
    expect((await syncMeetings(a.path, cloud)).uploaded, 1);
    expect(held(), hasLength(1));
    allow(true);
    expect((await syncMeetings(a.path, cloud)).uploaded, 0);
    expect(held(), isEmpty);
  }, skip: Platform.isWindows || _isRoot);

  test('a sync that still runs keeps its files when the app looks for stopped ones', () async {
    _meeting(a);
    cloud.meanwhile = (_) async {
      cloud.meanwhile = null;
      await recoverMeetingSync(a.path).catchError((Object _) {}); // Windows does not let it in at all
    };
    expect((await syncMeetings(a.path, cloud)).uploaded, 1);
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
