import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/bookmarks.dart';
import 'package:meeting_recorder/ui/bookmarks.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory folder;
  late File metadata;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('recorder-bookmarks-');
    metadata = File(p.join(folder.path, 'meeting.json'))
      ..writeAsStringSync(
        jsonEncode({'finished': false, 'title': 'Synthetic session'}),
      );
    addTearDown(() => folder.deleteSync(recursive: true));
  });

  test('retains the audio offsets and other meeting metadata across edits', () {
    final later = addMeetingBookmark(folder.path, 42.7456);
    final first = addMeetingBookmark(
      folder.path,
      2.75,
      note: '  Follow up next week  ',
    );
    final sameTime = addMeetingBookmark(folder.path, 2.75);

    editMeetingBookmark(
      folder.path,
      later.id,
      note: 'Read agenda',
      document: 'https://example.com/agenda',
    );
    final bookmarks = readMeetingBookmarks(folder.path);

    expect(sameTime.id, isNot(first.id));
    expect(bookmarks.map((bookmark) => bookmark.milliseconds), [
      2750,
      2750,
      42746,
    ]);
    expect(
      bookmarks.singleWhere((bookmark) => bookmark.id == first.id).note,
      'Follow up next week',
    );
    expect(bookmarks.last.document, Uri.parse('https://example.com/agenda'));
    expect(bookmarks.last.seconds, 42.746);
    expect(
      jsonDecode(metadata.readAsStringSync()),
      containsPair('finished', false),
    );
    expect(
      jsonDecode(metadata.readAsStringSync()),
      containsPair('title', 'Synthetic session'),
    );

    editMeetingBookmark(folder.path, later.id, note: '', document: '');
    expect(readMeetingBookmarks(folder.path).last.document, isNull);
    removeMeetingBookmark(folder.path, later.id);
    expect(readMeetingBookmarks(folder.path), hasLength(2));
    expect(folder.listSync().map((file) => p.basename(file.path)), [
      'meeting.json',
    ]);
  });

  test(
    'rejects unsafe URLs and invalid audio positions without changing metadata',
    () {
      final before = metadata.readAsStringSync();
      for (final url in [
        'file:///tmp/agenda.txt',
        'https:example.com',
        'https://name@example.com',
        'javascript:alert(1)',
      ]) {
        expect(bookmarkDocumentUrl(url), isNull, reason: url);
        expect(
          () => addMeetingBookmark(folder.path, 0, document: url),
          throwsFormatException,
        );
      }
      for (final seconds in [-1.0, double.nan, double.infinity]) {
        expect(
          () => addMeetingBookmark(folder.path, seconds),
          throwsFormatException,
        );
      }
      expect(metadata.readAsStringSync(), before);
    },
  );

  test('an unreadable metadata file is not replaced', () {
    const invalid = '{incomplete';
    metadata.writeAsStringSync(invalid);
    expect(() => addMeetingBookmark(folder.path, 0), throwsFormatException);
    expect(metadata.readAsStringSync(), invalid);
  });

  testWidgets('adds a bookmark and jumps to the captured audio position', (
    tester,
  ) async {
    var position = 17.25;
    double? jumped;
    var updates = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BookmarksButton(
            folder: folder.path,
            canEdit: () => true,
            position: () => position,
            onChanged: () => updates++,
            onJump: (time) => jumped = time,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Bookmarks'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bookmark current time'));
    await tester.pumpAndSettle();
    position = 25;
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Note (optional)'),
      'Check the checklist',
    );
    await tester.tap(find.text('Save bookmark'));
    await tester.pumpAndSettle();
    expect(find.text('Check the checklist'), findsOneWidget);
    expect(updates, 1);
    await tester.tap(find.byTooltip('Play from 0:17'));
    await tester.pumpAndSettle();
    expect(jumped, 17.25);
  });

  testWidgets('checks the processing guard again before writing a bookmark', (
    tester,
  ) async {
    var canEdit = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BookmarksButton(
            folder: folder.path,
            canEdit: () => canEdit,
            position: () => 17.25,
            onChanged: () => fail('A locked meeting was changed.'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Bookmarks'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bookmark current time'));
    await tester.pumpAndSettle();
    canEdit = false;
    await tester.tap(find.text('Save bookmark'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Wait for the meeting to finish processing before editing bookmarks.',
      ),
      findsOneWidget,
    );
    expect(readMeetingBookmarks(folder.path), isEmpty);
  });
}
