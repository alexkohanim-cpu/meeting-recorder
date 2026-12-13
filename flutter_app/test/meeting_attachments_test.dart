import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/bookmarks.dart';
import 'package:meeting_recorder/engine/meeting_attachments.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory scratch;
  late Directory meeting;
  late File metadata;

  File source(String name, List<int> bytes) =>
      File(p.join(scratch.path, name))..writeAsBytesSync(bytes);

  setUp(() {
    scratch = Directory.systemTemp.createTempSync('meeting-attachment-test-');
    meeting = Directory(p.join(scratch.path, 'meeting'))..createSync();
    metadata = File(p.join(meeting.path, 'meeting.json'))
      ..writeAsStringSync('{"title":"Synthetic session","finished":true}');
    addTearDown(() => scratch.deleteSync(recursive: true));
  });

  test(
    'copies into the meeting with a bookmark, independent of the original',
    () async {
      final bookmark = addMeetingBookmark(meeting.path, 18.5);
      final picked = source(
        'test agenda.txt',
        utf8.encode('Synthetic agenda\n'),
      );
      final item = await addMeetingAttachment(
        meeting.path,
        picked,
        displayName: 'Agenda.txt',
        bookmarkId: bookmark.id,
      );
      picked.deleteSync();
      final saved = readMeetingAttachments(meeting.path).single;
      final copy = meetingAttachmentFile(meeting.path, saved);

      expect(saved.id, item.id);
      expect(saved.bookmarkId, bookmark.id);
      expect(saved.displayName, 'Agenda.txt');
      expect(saved.mimeType, 'text/plain');
      expect(saved.hash, matches(r'^[0-9a-f]{64}$'));
      expect(saved.bytes, 17);
      expect(p.basename(copy.path), '${saved.hash}.txt');
      expect(copy.readAsStringSync(), 'Synthetic agenda\n');
      expect(await verifyMeetingAttachment(copy, saved), isTrue);
      final written = metadata.readAsStringSync();
      expect(written, contains('Synthetic session'));
      expect(written, isNot(contains(scratch.path)));
      expect(written, isNot(contains('Synthetic agenda')));
    },
  );

  test(
    'rejects invalid types, unsafe names, empty files and sizes above 10 MB',
    () async {
      final good = source('agenda.txt', utf8.encode('Agenda'));
      final binary = source('binary.txt', [0, 4, 255]);
      final empty = source('empty.txt', []);
      final large = source('big.txt', []);
      large.openSync(mode: FileMode.append)
        ..truncateSync(10 * 1024 * 1024 + 1)
        ..closeSync();

      final original = metadata.readAsStringSync();
      for (final (file, name) in [
        (good, 'impostor.pdf'),
        (good, 'unsafe.svg'),
        (good, '../unsafe.txt'),
        (good, 'unsafe\\file.txt'),
        (binary, 'binary.txt'),
        (empty, 'empty.txt'),
        (large, 'big.txt'),
      ]) {
        await expectLater(
          addMeetingAttachment(meeting.path, file, displayName: name),
          throwsFormatException,
        );
      }
      expect(metadata.readAsStringSync(), original);
      expect(readMeetingAttachments(meeting.path), isEmpty);
    },
  );

  test(
    'rejects unsafe local directory or metadata links',
    () async {
      final outside = Directory(p.join(scratch.path, 'outside'))..createSync();
      final picked = source('agenda.txt', utf8.encode('Agenda'));
      final dirLink = Link(p.join(meeting.path, 'attachments'))
        ..createSync(outside.path);
      await expectLater(
        addMeetingAttachment(meeting.path, picked, displayName: 'Agenda.txt'),
        throwsStateError,
      );
      expect(outside.listSync(), isEmpty);
      dirLink.deleteSync();
      final outsideMetadata = metadata.renameSync(
        p.join(outside.path, 'meeting.json'),
      );
      Link(metadata.path).createSync(outsideMetadata.path);
      await expectLater(
        addMeetingAttachment(meeting.path, picked, displayName: 'Agenda.txt'),
        throwsFormatException,
      );
      expect(
        outsideMetadata.readAsStringSync(),
        '{"title":"Synthetic session","finished":true}',
      );
    },
    skip: Platform.isWindows
        ? 'Symbolic links on Windows require Developer Mode.'
        : false,
  );

  test(
    'deduplicates bytes and keeps them until the last reference is removed',
    () async {
      final picked = source('agenda.txt', utf8.encode('Agenda'));
      final bookmark = addMeetingBookmark(meeting.path, 32);
      final whole = await addMeetingAttachment(
        meeting.path,
        picked,
        displayName: 'Agenda.txt',
      );
      final repeated = await addMeetingAttachment(
        meeting.path,
        picked,
        displayName: 'Copy of agenda.txt',
      );
      final linked = await addMeetingAttachment(
        meeting.path,
        picked,
        displayName: 'Agenda.txt',
        bookmarkId: bookmark.id,
      );
      expect(repeated.id, whole.id);
      expect(linked.id, isNot(whole.id));
      final content = meetingAttachmentFile(meeting.path, linked);
      expect(content.path, meetingAttachmentFile(meeting.path, whole).path);
      removeMeetingAttachment(meeting.path, whole.id);
      expect(content.existsSync(), isTrue);
      removeMeetingAttachment(meeting.path, linked.id);
      expect(content.existsSync(), isFalse);
      expect(readMeetingAttachments(meeting.path), isEmpty);
    },
  );

  test(
    'checks aggregate caps and leaves previously saved metadata intact',
    () async {
      final original = jsonEncode({
        'recorderAttachments': {
          'version': 1,
          'files': [
            for (var i = 1; i <= 5; i++)
              {
                'id': i.toRadixString(16).padLeft(24, '0'),
                'hash': i.toRadixString(16).padLeft(64, '0'),
                'bytes': 10 * 1024 * 1024,
                'name': 'Attachment $i.txt',
              },
          ],
        },
      });
      metadata.writeAsStringSync(original);
      final picked = source('agenda.txt', utf8.encode('Agenda'));
      await expectLater(
        addMeetingAttachment(meeting.path, picked, displayName: 'Agenda.txt'),
        throwsStateError,
      );
      expect(metadata.readAsStringSync(), original);
      expect(readMeetingAttachments(meeting.path), hasLength(5));
    },
  );

  test(
    'installs and verifies a captured descriptor independently in two copies',
    () async {
      final picked = source('agenda.txt', utf8.encode('Agenda'));
      final changed = source('different.txt', utf8.encode('Edited'));
      final item = await addMeetingAttachment(
        meeting.path,
        picked,
        displayName: 'Agenda.txt',
      );
      final other = Directory(p.join(scratch.path, 'copy'))..createSync();
      metadata.copySync(p.join(other.path, 'meeting.json'));
      final file = meetingAttachmentFile(other.path, item);
      expect(
        await installMeetingAttachment(other.path, item, changed),
        isFalse,
      );
      expect(file.existsSync(), isFalse);
      expect(await installMeetingAttachment(other.path, item, picked), isTrue);
      expect(await verifyMeetingAttachment(file, item), isTrue);

      file.deleteSync();
      final pending = installMeetingAttachment(other.path, item, picked);
      removeMeetingAttachment(other.path, item.id);
      expect(await pending, isFalse);
      expect(file.existsSync(), isFalse);
      expect(
        await verifyMeetingAttachment(
          meetingAttachmentFile(meeting.path, item),
          item,
        ),
        isTrue,
      );
    },
  );

  test(
    'checks the processing gate at commit without leaving a copied file',
    () async {
      final picked = source('agenda.txt', utf8.encode('Agenda'));
      await expectLater(
        addMeetingAttachment(
          meeting.path,
          picked,
          displayName: 'Agenda.txt',
          canCommit: () => false,
        ),
        throwsStateError,
      );
      expect(readMeetingAttachments(meeting.path), isEmpty);
      expect(
        Directory(p.join(meeting.path, 'attachments')).listSync(),
        isEmpty,
      );
    },
  );
}
