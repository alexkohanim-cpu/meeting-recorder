import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/plain_error.dart';
import 'package:meeting_recorder/engine/title_choice.dart';
import 'package:meeting_recorder/engine/voices.dart' show Places;
import 'package:meeting_recorder/sync/calendars.dart';
import 'package:meeting_recorder/sync/microsoft_auth.dart';
import 'package:meeting_recorder/sync/outlook_calendar.dart';
import 'package:meeting_recorder/ui/calendars.dart';

const secret = 'made-up-secret-key';
const link = 'https://calendar.example.com/$secret/basic.ics';

String calendar(List<String> events, {String? name}) => [
  'BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Example//EN', if (name != null) 'X-WR-CALNAME:$name', ...events, 'END:VCALENDAR', '',
].join('\r\n');

String event(String uid, String start, String end, {String? title, List<String> more = const []}) => [
  'BEGIN:VEVENT', 'UID:$uid', 'DTSTAMP:20250101T000000Z', 'DTSTART:$start', 'DTEND:$end', 'SUMMARY:${title ?? uid}', ...more, 'END:VEVENT',
].join('\r\n');

void main() {
  late Directory config;
  String? before;
  var now = DateTime.utc(2025, 3, 10, 12);
  late http.Response Function(http.Request) answer;
  final asked = <Uri>[];
  Calendars make() => Calendars(
    client: () => MockClient((request) async {
      asked.add(request.url);
      return answer(request);
    }),
    clock: () => now,
  );
  http.Response ok(String text) => http.Response.bytes(utf8.encode(text), 200);

  setUp(() {
    config = Directory.systemTemp.createTempSync('calendars-');
    before = Places.configDirOverride;
    Places.configDirOverride = config.path;
    now = DateTime.utc(2025, 3, 10, 12);
    asked.clear();
  });
  tearDown(() {
    Places.configDirOverride = before;
    config.deleteSync(recursive: true);
  });

  test('takes only encrypted links', () {
    expect('${calendarLink(' webcal://calendar.example.com/a.ics ')}', 'https://calendar.example.com/a.ics');
    for (final bad in ['http://calendar.example.com/a.ics', 'calendar', 'file:///etc/hosts', '', 'https://a:b@localhost/']) {
      expect(calendarLink(bad), isNull, reason: bad);
    }
  });

  test('keeps events a calendar no longer lists, and forgets the ones called off or moved', () async {
    final calendars = make();
    answer = (_) => ok(calendar([
      event('past', '20250310T080000Z', '20250310T090000Z'),
      event('off', '20250310T090000Z', '20250310T100000Z'),
      event('later', '20250311T080000Z', '20250311T090000Z'),
      event('dropped', '20250312T080000Z', '20250312T090000Z'),
      'BEGIN:VEVENT\r\nUID:day\r\nDTSTAMP:20250101T000000Z\r\nDTSTART;VALUE=DATE:20250310\r\nSUMMARY:All day\r\nEND:VEVENT',
    ], name: 'School events'));
    await calendars.addLink(link);
    expect(calendars.sources.single.name, 'School events');
    expect(calendars.events().map((e) => e.title), unorderedEquals(['past', 'off', 'later', 'dropped']));

    now = now.add(const Duration(hours: 2));
    answer = (_) => ok(calendar([
      event('off', '20250310T090000Z', '20250310T100000Z', more: ['STATUS:CANCELLED']),
      event('later', '20250311T100000Z', '20250311T110000Z'),
    ]));
    await calendars.refresh();
    final events = calendars.events();
    expect(events.map((e) => e.title), unorderedEquals(['past', 'later']));
    expect(events.singleWhere((e) => e.title == 'later').start, DateTime.utc(2025, 3, 11, 10));
  });

  test('works without a connection and reads again only after a while', () async {
    final calendars = make();
    answer = (_) => ok(calendar([event('past', '20250310T080000Z', '20250310T090000Z')]));
    await calendars.addLink(link);
    await calendars.refresh();
    expect(asked, hasLength(1));
    now = now.add(const Duration(hours: 2));
    answer = (request) => throw http.ClientException('No route', request.url);
    await calendars.refresh();
    expect(asked, hasLength(2));
    expect(calendars.events().single.title, 'past');
    expect(calendars.sources.single.trouble, isNotNull);
    expect(make().events().single.title, 'past'); // after a restart too
  });

  test('never shows or logs a link, and keeps it for this person only', () async {
    final log = <String>[];
    final print = debugPrint;
    debugPrint = (text, {wrapWidth}) => log.add('$text');
    addTearDown(() => debugPrint = print);
    final calendars = make();
    for (final reply in <http.Response Function(http.Request)>[
      (r) => throw http.ClientException('No route to $link', r.url),
      (_) => http.Response('not here', 404),
      (_) => ok('<html>Sign in</html>'),
      (_) => http.Response('', 302, headers: {'location': 'http://calendar.example.com/$secret'}),
    ]) {
      answer = reply;
      final error = await calendars.addLink(link).then<Object?>((_) => null, onError: (Object e) => e);
      expect(error, isA<PlainError>());
      expect('$error', isNot(contains(secret)));
    }
    expect(calendars.sources, isEmpty);
    answer = (_) => ok(calendar([]));
    await calendars.addLink(link);
    expect('${calendars.sources}', isNot(contains(secret)));
    expect(calendars.sources.single.name, 'calendar.example.com');
    now = now.add(const Duration(days: 1));
    answer = (r) => throw http.ClientException('No route to $link', r.url);
    await calendars.refresh();
    expect(calendars.sources.single.trouble, isNot(contains(secret)));
    expect(log.join(), isNot(contains(secret)));
    if (!Platform.isWindows) {
      expect(File('${config.path}/calendars.json').statSync().mode & 0x3f, 0);
      for (final file in Directory('${config.path}/calendars').listSync()) {
        expect(file.statSync().mode & 0x3f, 0);
      }
    }
    final source = calendars.sources.single;
    await calendars.remove(source);
    expect(File('${config.path}/calendars.json').readAsStringSync(), isNot(contains(secret)));
    expect(Directory('${config.path}/calendars').listSync(), isEmpty);
  });

  test('follows a safe redirect and stops at a calendar that is too big', () async {
    final calendars = make();
    answer = (r) => r.url.path == '/new.ics' ? ok(calendar([event('a', '20250310T080000Z', '20250310T090000Z')])) : http.Response('', 301, headers: {'location': '/new.ics'});
    await calendars.addLink(link);
    expect(calendars.events(), hasLength(1));
    answer = (_) => http.Response.bytes(Uint8List(maxLinkedCalendarBytes + 1), 200);
    await expectLater(calendars.addLink('https://calendar.example.com/big.ics'), throwsA(isA<PlainError>()));
  });

  test('the calendar remembered for matching is read as it is now, also through a link to a file', () async {
    final real = File('${config.path}/elsewhere.ics')..writeAsStringSync(calendar([event('one', '20250310T080000Z', '20250310T090000Z')]));
    final saved = '${config.path}/match-calendar.ics';
    Platform.isWindows ? real.copySync(saved) : Link(saved).createSync(real.path);
    final calendars = make();
    expect(calendars.sources.single.kind, CalendarKind.file);
    await calendars.refresh();
    expect(calendars.events().single.title, 'one');
    if (!Platform.isWindows) {
      real.writeAsStringSync(calendar([event('two', '20250310T100000Z', '20250310T110000Z')]));
      now = now.add(const Duration(hours: 2));
      await calendars.refresh();
      expect(calendars.events().map((e) => e.title), contains('two'));
      await calendars.remove(calendars.sources.single);
      expect(real.existsSync(), isTrue);
    }
    expect(make().sources.where((s) => s.name != 'Calendar file'), isEmpty);
  });

  test('a series, who is invited and free time come from the file', () async {
    final calendars = make();
    await calendars.addFile(utf8.encode(calendar([
      event('club', '20250303T150000Z', '20250303T160000Z', more: ['RRULE:FREQ=WEEKLY;COUNT=3', 'ORGANIZER;CN=Sam Park:mailto:sam@example.com', 'ATTENDEE;CN=Riley Chen:mailto:riley@example.com', 'ATTENDEE:mailto:nobody@example.com']),
      event('note', '20250310T080000Z', '20250310T081500Z', more: ['TRANSP:TRANSPARENT']),
    ])), 'mine.ics');
    final club = calendars.events().where((e) => e.title == 'club').toList();
    expect(club, hasLength(3));
    expect(club.first.people, ['Sam Park', 'Riley Chen']);
    expect(club.first.seriesLabel, 'club');
    expect(calendars.events().singleWhere((e) => e.title == 'note').free, isTrue);
    await expectLater(calendars.addFile(utf8.encode('hello'), 'x.ics'), throwsA(isA<PlainError>()));
  });

  group('Outlook', () {
    Map<String, Object?> item(String title, {Map<String, Object?> more = const {}}) => {
      'iCalUId': title, 'subject': title, 'isAllDay': false, 'isCancelled': false, 'showAs': 'busy', 'type': 'singleInstance',
      'start': {'dateTime': '2025-03-10T15:00:00.0000000', 'timeZone': 'UTC'}, 'end': {'dateTime': '2025-03-10T16:00:00.0000000', 'timeZone': 'UTC'},
      'organizer': {'emailAddress': {'name': 'Sam Park', 'address': 'sam@example.com'}},
      'attendees': [{'emailAddress': {'name': 'riley@example.com', 'address': 'riley@example.com'}}],
      ...more,
    };

    test('reads names, times and people, on every page, and gives the key to Microsoft only', () async {
      final urls = <Uri>[];
      final client = MockClient((r) async {
        urls.add(r.url);
        expect(r.headers['Authorization'], 'Bearer key');
        final first = urls.length == 1;
        return http.Response(jsonEncode({
          'value': first
              ? [item('Plan'), item('Day', more: {'isAllDay': true}), item('Off', more: {'isCancelled': true}), item('No', more: {'responseStatus': {'response': 'declined'}})]
              : [item('Second', more: {'showAs': 'free', 'type': 'occurrence'})],
          '@odata.nextLink': first ? 'https://graph.microsoft.com/v1.0/next' : 'https://other.example.com/next',
        }), 200);
      });
      final read = await readOutlook(({refresh = false}) async => 'key', DateTime.utc(2025), DateTime.utc(2026), client: client);
      expect(urls, hasLength(2));
      expect(urls.first.queryParameters[r'$select'], isNot(contains('body')));
      expect(read.events.map((e) => e.title), ['Plan', 'Second']);
      expect(read.events.first.start, DateTime.utc(2025, 3, 10, 15));
      expect(read.events.first.people, ['Sam Park']);
      expect((read.events.last.free, read.events.last.seriesLabel), (true, 'Second'));
      expect(read.cancelled, hasLength(2));
    });

    test('an expired key is renewed once', () async {
      final keys = <bool>[];
      final client = MockClient((r) async => keys.length == 1 ? http.Response('', 401) : http.Response('{"value":[]}', 200));
      await readOutlook(({refresh = false}) async {
        keys.add(refresh);
        return 'key';
      }, DateTime.utc(2025), DateTime.utc(2026), client: client);
      expect(keys, [false, true]);
      await expectLater(
        readOutlook(({refresh = false}) async => 'key', DateTime.utc(2025), DateTime.utc(2026), client: MockClient((_) async => http.Response('', 403))),
        throwsA(isA<PlainError>()),
      );
    });

    test('is a sign-in of its own, and a school that forbids it is recognised', () {
      expect(identical(MicrosoftAuth.calendar, MicrosoftAuth.instance), isFalse);
      expect(MicrosoftAuth.blockedByWork('AADSTS90094: The grant requires admin permission.'), isTrue);
      expect(MicrosoftAuth.blockedByWork('AADSTS65001: No consent.'), isTrue);
      expect(MicrosoftAuth.blockedByWork('Need admin approval'), isTrue);
      expect(MicrosoftAuth.blockedByWork('AADSTS65004: User declined to consent.'), isFalse);
      expect(MicrosoftAuth.blockedByWork(null), isFalse);
    });
  });

  testWidgets('weekly meetings are added and removed, and a wrong link is refused in place', (tester) async {
    tester.view.physicalSize = const Size(360, 640); // a small phone
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prior = Calendars.instance;
    Calendars.instance = make();
    addTearDown(() => Calendars.instance = prior);
    Calendars.instance.saveRegular([const RegularMeeting('Garden club', DateTime.wednesday, 15 * 60)]);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => showCalendars(c), child: const Text('Open'))))));
    Future<void> tap(Finder what) async {
      await tester.ensureVisible(what);
      await tester.pumpAndSettle();
      await tester.tap(what);
      await tester.pumpAndSettle();
    }

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Wednesdays at 3:00 PM'), findsOneWidget);
    await tap(find.byTooltip('Remove Garden club'));
    expect(find.text('Garden club'), findsNothing);

    await tap(find.text('Add a weekly meeting'));
    await tester.enterText(find.byType(TextField).first, 'Book circle');
    await tester.pump();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(Calendars.instance.regular.single.name, 'Book circle');

    await tap(find.text('Add a link'));
    await tester.enterText(find.byType(TextField), 'http://calendar.example.com/a.ics');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.textContaining('starts with https://'), findsOneWidget);
    expect(asked, isEmpty);
  });
}
