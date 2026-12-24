// Whatever happens to a sync, no recording and no edit is lost, and the devices agree in the end: the app is ended,
// refused a change or out of space at any step, someone writes a note at any moment, and all of it in random order.
@Timeout(Duration(minutes: 2)) // Windows takes several times as long for its files
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart' show readMeeting;
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/engine/meeting_sync.dart';
import 'package:path/path.dart' as p;

enum _Trouble { none, ended, endedHalfway, refused, full }

/// A device's disk as the app sees it. The [trouble] begins with change number [at].
base class _Disk extends IOOverrides {
  _Disk([this.trouble = _Trouble.none, this.at = 1]);
  final _Trouble trouble;
  final int at;
  int changes = 0, waits = 0;
  bool Function() full = () => false;
  void Function()? meanwhile; // what else happens on the device while the sync waits
  void Function()? before; // what another computer does right before a change
  bool _others = false; // what they do does not go through here

  Future<R> run<R>(Future<R> Function() sync) => IOOverrides.runWithIOOverrides(sync, this);

  void _let(void Function()? others) {
    if (others == null || _others) return;
    _others = true;
    try {
      others();
    } finally {
      _others = false;
    }
  }

  T change<T>(String path, T Function() effect, {bool room = false, void Function()? half}) {
    changes++;
    _let(before);
    final fails = switch (trouble) {
      _Trouble.none => room && full(),
      _Trouble.refused => changes == at,
      _Trouble.full => room && changes >= at,
      _Trouble.ended || _Trouble.endedHalfway => changes >= at, // nothing the app still does has an effect
    };
    if (!fails) return effect();
    if (changes == at && trouble == _Trouble.endedHalfway) half?.call();
    throw FileSystemException(trouble.name, path);
  }

  Future<T> later<T>(T Function() what) async {
    waits++;
    _let(meanwhile);
    return what();
  }

  @override
  File createFile(String path) => _others ? super.createFile(path) : _File(super.createFile(path), this);
  @override
  Directory createDirectory(String path) =>
      _others ? super.createDirectory(path) : _Directory(super.createDirectory(path), this);
}

/// Only what the sync uses.
class _File implements File {
  _File(this._file, this._disk);
  final File _file;
  final _Disk _disk;

  @override
  String get path => _file.path;
  @override
  bool existsSync() => _file.existsSync();
  @override
  Future<bool> exists() => _disk.later(_file.existsSync);
  @override
  int lengthSync() => _file.lengthSync();
  @override
  Future<int> length() => _disk.later(_file.lengthSync);
  @override
  FileStat statSync() => _file.statSync();
  @override
  Future<FileStat> stat() => _disk.later(_file.statSync);
  @override
  Uint8List readAsBytesSync() => _file.readAsBytesSync();
  @override
  Stream<List<int>> openRead([int? start, int? end]) => Stream.fromFuture(_disk.later(_file.readAsBytesSync));
  @override
  String readAsStringSync({Encoding encoding = utf8}) => _file.readAsStringSync(encoding: encoding);
  @override
  Future<String> readAsString({Encoding encoding = utf8}) => _disk.later(_file.readAsStringSync);
  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) => mode == FileMode.read || _file.existsSync()
      ? _file.openSync(mode: mode)
      : _disk.change(path, () => _file.openSync(mode: mode), room: true);
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) => _disk.later(() => openSync(mode: mode));
  @override
  void writeAsBytesSync(List<int> bytes, {FileMode mode = FileMode.write, bool flush = false}) =>
      _disk.change(path, () => _file.writeAsBytesSync(bytes),
          room: true, half: () => _file.writeAsBytesSync(bytes.sublist(0, bytes.length ~/ 2)));
  @override
  void writeAsStringSync(String contents,
          {FileMode mode = FileMode.write, Encoding encoding = utf8, bool flush = false}) =>
      writeAsBytesSync(encoding.encode(contents));
  @override
  Future<File> writeAsString(String contents,
          {FileMode mode = FileMode.write, Encoding encoding = utf8, bool flush = false}) =>
      _disk.later(() => this..writeAsStringSync(contents));
  @override
  Future<File> copy(String newPath) => _disk.later(() => File(newPath)..writeAsBytesSync(_file.readAsBytesSync()));
  @override
  File renameSync(String newPath) => _disk.change(path, () => _file.renameSync(newPath));
  @override
  Future<File> rename(String newPath) => _disk.later(() => renameSync(newPath));
  @override
  void deleteSync({bool recursive = false}) => _disk.change(path, _file.deleteSync);
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('File: ${invocation.memberName}');
}

class _Directory implements Directory {
  _Directory(this._folder, this._disk);
  final Directory _folder;
  final _Disk _disk;

  @override
  String get path => _folder.path;
  @override
  bool existsSync() => _folder.existsSync();
  @override
  FileStat statSync() => _folder.statSync();
  @override
  List<FileSystemEntity> listSync({bool recursive = false, bool followLinks = true}) => [
        for (final entry in _sorted(_folder, recursive: recursive))
          switch (entry) { File() => _File(entry, _disk), Directory() => _Directory(entry, _disk), _ => entry },
      ];
  @override
  void createSync({bool recursive = false}) {
    if (!existsSync()) _disk.change(path, () => _folder.createSync(recursive: recursive), room: true);
  }

  @override
  Directory createTempSync([String? prefix]) =>
      _disk.change(path, () => _folder.createTempSync(prefix), room: true);
  @override
  Directory renameSync(String newPath) => _disk.change(path, () => _folder.renameSync(newPath));
  @override
  Future<Directory> rename(String newPath) => _disk.later(() => renameSync(newPath));
  @override
  void deleteSync({bool recursive = false}) => _disk.change(path, () => _folder.deleteSync(recursive: recursive),
      half: () => _folder.listSync(recursive: true).whereType<File>().firstOrNull?.deleteSync());
  @override
  Future<Directory> delete({bool recursive = false}) => _disk.later(() => this..deleteSync(recursive: recursive));
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('Folder: ${invocation.memberName}');
}

/// In the same order on every computer, so that a history that fails can be looked at again.
List<FileSystemEntity> _sorted(Directory folder, {bool recursive = false}) =>
    folder.listSync(recursive: recursive, followLinks: false)..sort((a, b) => a.path.compareTo(b.path));

Iterable<Directory> _folders(Directory folder) =>
    folder.existsSync() ? _sorted(folder).whereType<Directory>() : const [];

void _copy(Directory from, Directory to) {
  to.createSync(recursive: true);
  for (final entry in from.listSync()) {
    final there = p.join(to.path, p.basename(entry.path));
    entry is Directory ? _copy(entry, Directory(there)) : (entry as File).copySync(there);
  }
}

/// Every recording and every edit is a text of its own here, so that one that is gone is missed.
int _count = 0;
String _sound() => 'Sound ${++_count}';
final _edit = RegExp(r'Edit \d+');

Set<String> _soundsIn(Map<String, String> files) => {
      for (final name in ['audio.wav', 'second.wav']) ?files[name],
    };
Set<String> _editsIn(Map<String, String> files) => {
      for (final name in ['meeting.json', 'transcript.json'])
        for (final edit in _edit.allMatches(files[name] ?? '')) edit[0]!,
    };

/// What is in Drive. No version may come there without its files, its recording or an edit the one before it had.
class _Drive {
  final objects = <String, List<int>>{};

  Map<String, dynamic> version(String hash) =>
      jsonDecode(utf8.decode(objects['revision-$hash']!)) as Map<String, dynamic>;
  Iterable<Map<String, dynamic>> get versions =>
      [for (final key in objects.keys) if (key.startsWith('revision-')) version(key.substring(9))];
  Map<String, String> files(Map<String, dynamic> version) => {
        for (final MapEntry(:key, :value) in (version['files'] as Map).entries)
          key as String: utf8.decode(objects['blob-${(value as Map)['sha256']}']!),
      };
}

class _Connection implements MeetingCloud {
  _Connection(this._drive, this._disk, this._calls);
  final _Drive _drive;
  final _Disk _disk;
  int _calls; // then it is offline

  Future<T> _call<T>(T Function() what) =>
      _disk.later(() => _calls-- > 0 ? what() : throw const SocketException('offline'));
  @override
  Future<Set<String>> list() => _call(() => {..._drive.objects.keys});
  @override
  Future<void> download(String key, File destination, {required int maxBytes}) =>
      _call(() => destination.writeAsBytesSync(_drive.objects[key]!));
  @override
  Future<void> upload(String key, File source) => _call(() {
        final bytes = source.readAsBytesSync();
        expect(key, endsWith('${sha256.convert(bytes)}'));
        if (key.startsWith('revision-')) {
          final version = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>, files = _drive.files(version);
          expect(files, contains('audio.wav'));
          if (version['parent'] case final String parent) {
            expect(_editsIn(files), containsAll(_editsIn(_drive.files(_drive.version(parent)))));
          }
        }
        _drive.objects[key] = bytes;
      });
}

class _Device {
  _Device(this.root) {
    root.createSync(recursive: true);
  }
  final Directory root;
  final shown = <String>{}; // meetings on the screen
  final deleted = <String>{}; // meetings someone deleted here
  Set<String> had = {};

  Directory get work => Directory(p.join(root.path, '.meeting-cloud-v1'));
  Directory meeting(String name) => Directory(p.join(root.path, name));
  List<Directory> get meetings =>
      [for (final folder in _folders(root)) if (!p.basename(folder.path).startsWith('.')) folder];

  static Map<String, String> _files(Directory folder) =>
      {for (final file in folder.listSync().whereType<File>()) p.basename(file.path): file.readAsStringSync()};

  Set<String> get edits => {
        for (final folder in [...meetings, ..._folders(Directory(p.join(work.path, 'swap')))])
          ..._editsIn(_files(folder)),
      };
  Set<String> get sounds => {
        for (final folder in [
          ...meetings,
          ..._folders(Directory(p.join(work.path, 'swap'))),
          for (final slot in _folders(Directory(p.join(work.path, 'previous-versions')))) ..._folders(slot),
        ])
          ..._soundsIn(_files(folder)),
      };

  void forget() => had = {...sounds, ...edits}; // what someone deleted or replaced

  void check(String when) {
    final has = {...sounds, ...edits};
    expect(had.difference(has), isEmpty, reason: '${root.path} $when');
    for (final meeting in meetings) {
      expect(_files(meeting), contains('audio.wav'), reason: '${meeting.path} $when');
    }
    had = has;
  }

  Future<MeetingSyncResult> sync(_Drive drive, {_Disk? disk, int calls = 1 << 30}) {
    final own = disk ?? _Disk();
    return own.run(() => syncMeetings(root.path, _Connection(drive, own, calls),
        protectReplacement: (folder) => shown.contains(p.basename(folder))));
  }

  /// A sync in trouble, and the next start of the app when it was ended.
  Future<void> trySync(_Drive drive, _Disk disk, {int calls = 1 << 30}) async {
    try {
      await sync(drive, disk: disk, calls: calls);
    } on Exception {
      // The person sees that it did not finish.
    }
    check('after a sync with trouble ${disk.trouble.name} at ${disk.at}');
    if (disk.trouble case _Trouble.ended || _Trouble.endedHalfway) {
      shown.clear();
      await recoverMeetingSync(root.path);
      check('at the next start');
    }
  }

  void record(String name) {
    final folder = meeting(name)..createSync();
    File(p.join(folder.path, 'audio.wav')).writeAsStringSync(_sound());
    File(p.join(folder.path, 'meeting.json')).writeAsStringSync('{"started":"2026-02-27T09:00:00"}');
    File(p.join(folder.path, 'transcript.json')).writeAsStringSync(jsonEncode({
      'edits': <String>[],
      'turns': [{'start': 0.0, 'end': 5.0, 'spk': 0, 'text': 'I will send the garden budget on Friday.'}],
    }));
  }

  /// Someone adds a second recording to a meeting, or another one in its place.
  void combine(Directory meeting) => File(p.join(meeting.path, 'second.wav')).writeAsStringSync(_sound());

  /// Someone writes a note, or corrects the transcript.
  void change(Directory meeting, {required bool transcript}) {
    final edit = 'Edit ${++_count}';
    had.add(edit);
    if (!transcript) {
      return editMeetingMetadata(meeting.path, (metadata, save) {
        metadata['edits'] = [...metadata['edits'] as List? ?? const [], edit];
        save();
      });
    }
    final file = File(p.join(meeting.path, 'transcript.json')), data = jsonDecode(file.readAsStringSync()) as Map;
    (data['edits'] as List).add(edit);
    file.writeAsStringSync(jsonEncode(data));
  }

  /// The app writes its quick summaries by itself, others in every [version] of the app.
  void summarize(int version) {
    for (final folder in meetings) {
      final meeting = readMeeting(folder)!, quick = generateMeetingNotes(meeting, previous: readMeetingNotes(meeting));
      putMeetingNotes(meeting, MeetingNotes(sourceDigest: quick.sourceDigest, template: quick.template,
          excerpts: quick.excerpts, revision: version), automatic: true);
    }
  }
}

const _names = ['2026-02-27_090000', '2026-02-28_090000', '2026-03-01_090000_Garden'];

void main() {
  late Directory temp;
  late _Drive drive;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('synthetic-sync-trouble-');
    drive = _Drive();
    _count = 0;
  });
  tearDown(() => temp.deleteSync(recursive: true));
  _Device device(String name) => _Device(Directory(p.join(temp.path, name)));

  /// After a sync without trouble [device] and Drive have the same edits, but for the meetings deleted here, and
  /// nothing is left behind.
  Future<MeetingSyncResult> expectAll(_Device device, String when) async {
    final result = await device.sync(drive);
    device.check(when);
    final sent = {for (final version in drive.versions) ..._editsIn(drive.files(version))};
    expect(sent, containsAll(device.edits), reason: when);
    expect(device.edits, containsAll({
      for (final version in drive.versions)
        if (!device.deleted.contains(version['id'])) ..._editsIn(drive.files(version)),
    }), reason: when);
    expect(_folders(device.work).map((folder) => p.basename(folder.path)),
        isNot(contains(anyOf('swap', startsWith('transfer-')))), reason: when);
    return result;
  }

  /// A device that is about to receive changes to two meetings the app wrote its summary of, one of them with
  /// another recording, and a new meeting.
  Future<_Device> behind(_Device other) async {
    final here = device('here');
    _names.take(2).forEach(other.record);
    for (final round in [1, 2]) {
      other.combine(other.meetings.first);
      for (final meeting in other.meetings) {
        other.change(meeting, transcript: false);
        other.change(meeting, transcript: true);
      }
      if (round == 2) other.record(_names.last);
      await other.sync(drive);
      if (round == 1) await here.sync(drive);
    }
    return here
      ..summarize(90)
      ..forget();
  }

  /// [go] with a copy of [start] and its own [disk] for one step after another, until a sync takes fewer [steps].
  Future<void> atEveryStep(_Device start, _Disk Function(int at, _Device here) disk,
      Future<void> Function(_Device here, _Disk disk) go, {int Function(_Disk disk)? steps}) async {
    final before = {...drive.objects};
    for (var at = 1, done = false; !done; at++) {
      final here = device('at-$at');
      _copy(start.root, here.root);
      drive.objects
        ..clear()
        ..addAll(before);
      final own = disk(at, here..forget());
      await go(here, own);
      await expectAll(here, 'at $at');
      done = (steps?.call(own) ?? own.changes) < at;
      here.root.deleteSync(recursive: true);
    }
  }

  for (final (trouble, words) in [(_Trouble.ended, 'at'), (_Trouble.endedHalfway, 'in the middle of')]) {
    test('a sync that is ended $words any step loses nothing, and the next one does the rest', () async {
      await atEveryStep(await behind(device('other')), (at, _) => _Disk(trouble, at),
          (here, disk) => here.trySync(drive, disk));
    });
  }

  test('a note written at any moment of a sync stays, and is sent', () async {
    await atEveryStep(await behind(device('other')), (at, here) {
      final disk = _Disk();
      return disk
        ..meanwhile = () {
          if (disk.waits == at) here.change(here.meeting(_names.first), transcript: false);
        };
    }, (here, disk) => here.trySync(drive, disk), steps: (disk) => disk.waits);
  });

  test('a second computer that shares the library and does not see the lock takes nothing away', () async {
    final other = device('other');
    await atEveryStep(await behind(other), (at, here) {
      final disk = _Disk(), swap = Directory(p.join(here.work.path, 'swap'));
      return disk
        ..before = () {
          // It receives the first meeting too: the folder that was there goes out of the way ...
          final old = here.meeting(_names.first), aside = Directory(p.join(swap.path, 'previous'));
          if (disk.changes != at || aside.existsSync() || !old.existsSync()) return;
          swap.createSync();
          File(p.join(swap.path, 'target')).writeAsStringSync(_names.first);
          old.renameSync(aside.path);
        };
    }, (here, disk) async {
      await here.trySync(drive, disk);
      // ... and the new one comes in its place.
      final there = here.meeting(_names.first);
      if (!there.existsSync()) _copy(other.meeting(_names.first), there);
    });
  });

  test('what a stopped sync left is whole or gone, should a second computer be using it', () async {
    for (final at in [1, 2]) {
      final here = device('$at'), transfer = Directory(p.join(here.work.path, 'transfer-1'));
      transfer.createSync(recursive: true);
      for (final name in ['audio.wav', 'second.wav']) {
        File(p.join(transfer.path, name)).writeAsStringSync(_sound());
      }
      File(p.join(here.work.path, 'lock')).createSync();
      await expectLater(_Disk(_Trouble.endedHalfway, at).run(() => recoverMeetingSync(here.root.path)), completes);
      expect(transfer.existsSync() ? transfer.listSync().length : 2, 2);
      await recoverMeetingSync(here.root.path);
      expect(here.work.listSync(), hasLength(1)); // the lock
    }
  });

  test('a stopped swap is finished on a full disk too, because what was on its way goes first', () async {
    final here = device('here')..record(_names.first);
    final transfer = Directory(p.join(here.work.path, 'transfer-1')), swap = Directory(p.join(here.work.path, 'swap'));
    _copy(here.meetings.single, Directory(p.join(swap.path, 'previous')));
    File(p.join(swap.path, 'target')).writeAsStringSync(_names.first);
    File(p.join(here.work.path, 'lock')).createSync();
    transfer.createSync(); // it fills the disk
    await (_Disk()..full = transfer.existsSync).run(() => recoverMeetingSync(here.root.path));
    expect(_folders(here.work).map((folder) => p.basename(folder.path)), ['previous-versions']);
  });

  test('two or three devices in random order lose nothing, and agree in the end', () async {
    for (var seed = 1; seed <= 20; seed++) {
      final random = Random(seed);
      T any<T>(List<T> of) => of[random.nextInt(of.length)];
      final devices = [for (var i = 0; i < 2 + seed % 2; i++) device('$seed-$i')];
      drive = _Drive();
      devices.first.record(_names.first);

      void something(_Device device) {
        if (device.meetings.isEmpty) return;
        final meeting = any(device.meetings);
        switch (random.nextInt(7)) {
          case 0 || 1 || 2:
            device.change(meeting, transcript: random.nextBool());
          case 3 || 4:
            device.summarize(90 + random.nextInt(3));
          case 5:
            device.shown.add(p.basename(meeting.path));
          case 6:
            device.shown.clear();
        }
      }

      for (var step = 0; step < 25; step++) {
        final here = any(devices);
        switch (random.nextInt(11)) {
          case 0:
            final name = any(_names);
            if (!devices.any((device) => device.meeting(name).existsSync())) here.record(name);
          case 1 when here.meetings.isNotEmpty:
            here
              ..combine(any(here.meetings))
              ..forget();
          case 2 when here.meetings.length > 1:
            final folder = here.meetings.first, synced = File(p.join(folder.path, '.meeting-cloud.json'));
            if (synced.existsSync()) here.deleted.add((jsonDecode(synced.readAsStringSync()) as Map)['id'] as String);
            folder.deleteSync(recursive: true);
            here.forget();
          case 3 || 4 || 5 || 6:
            something(here);
          default:
            final disk = _Disk(any([_Trouble.none, ..._Trouble.values]), 1 + random.nextInt(60))
              ..meanwhile = () => random.nextInt(15) == 0 ? something(here) : null;
            await here.trySync(drive, disk, calls: random.nextInt(4) == 0 ? random.nextInt(20) : 1 << 30);
        }
        here.check('in history $seed, step $step');
      }
      for (final device in [...devices, ...devices]) {
        device.shown.clear();
        await device.sync(drive);
      }
      for (final device in devices) {
        device.summarize(99); // the app writes it again: nothing to send
        final idle = await expectAll(device, 'at the end of history $seed');
        expect((idle.uploaded, idle.downloaded, idle.conflicts, idle.deferred), (0, 0, 0, 0), reason: 'history $seed');
      }
    }
  });
}
