// The calendars this device may read to name recordings: files, links and Outlook, and the meetings that
// come back every week. All of it stays in the settings folder on this device. A calendar's link is as
// good as a password, so it is never shown, logged, synced or part of an error.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../engine/calendar_match.dart';
import '../engine/plain_error.dart';
import '../engine/title_choice.dart';
import '../engine/voices.dart' show Places;
import 'microsoft_auth.dart';
import 'outlook_calendar.dart';

const maxLinkedCalendarBytes = 12 * 1024 * 1024;
const _back = Duration(days: 400), _ahead = Duration(days: 45);
const _badLink = 'The app could not read a calendar there. Check the link: it has to be the one for subscribing, and often ends in .ics.';

enum CalendarKind { file, link, outlook }

class CalendarSource {
  CalendarSource._(this.id, this.kind, this.name, this._url, this.updated, this.trouble);

  final String id;
  final CalendarKind kind;
  final String name;
  final String? _url;

  /// When it was last read.
  final DateTime? updated;

  /// Why it could not be read the last time, in words for the person; null when all is well.
  final String? trouble;

  CalendarSource _read(DateTime? at, String? trouble) => CalendarSource._(id, kind, name, _url, at ?? updated, trouble);

  Map<String, Object?> _toJson() => {
    'id': id,
    'kind': kind.name,
    'name': name,
    'url': ?_url,
    'updated': ?updated?.toUtc().toIso8601String(),
    'trouble': ?trouble,
  };

  static CalendarSource? _fromJson(Object? json) {
    if (json is! Map || json['id'] is! String || json['name'] is! String) return null;
    final id = json['id'] as String, kind = CalendarKind.values.asNameMap()[json['kind']];
    if (kind == null || !RegExp(r'^[0-9a-z]{4,40}$').hasMatch(id)) return null;
    final url = json['url'];
    if (kind == CalendarKind.link && url is! String) return null;
    return CalendarSource._(id, kind, json['name'] as String, url is String ? url : null,
        DateTime.tryParse('${json['updated']}'), json['trouble'] is String ? json['trouble'] as String : null);
  }

  @override
  String toString() => 'CalendarSource($id, ${kind.name})'; // never the link
}

class Calendars extends ChangeNotifier {
  Calendars({http.Client Function()? client, DateTime Function()? clock, Future<String> Function({bool refresh})? outlook})
    : _client = client ?? http.Client.new,
      _clock = clock ?? DateTime.now,
      _outlook = outlook ?? MicrosoftAuth.calendar.token;

  static Calendars instance = Calendars(); // replaced in tests

  final http.Client Function() _client;
  final DateTime Function() _clock;
  final Future<String> Function({bool refresh}) _outlook;

  static const _savedId = 'saved';
  File get _settings => File(p.join(Places.configDir, 'calendars.json'));
  File _part(String id, String kind) => File(p.join(Places.configDir, 'calendars', '$id.$kind'));

  /// The one remembered in "Match event" since 0.5.1; it may be a link to a file elsewhere on this computer.
  File get _saved => File(p.join(Places.configDir, 'match-calendar.ics'));

  Map<String, dynamic> _load() {
    try {
      return jsonDecode(_settings.readAsStringSync()) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  List<CalendarSource> _sourcesIn(Map<String, dynamic> data) => [
    for (final entry in data['sources'] as List? ?? const []) ?CalendarSource._fromJson(entry),
  ];

  List<CalendarSource> get sources {
    final all = _sourcesIn(_load());
    return [
      if (_saved.existsSync() && !all.any((s) => s.id == _savedId))
        CalendarSource._(_savedId, CalendarKind.file, 'Calendar file', null, null, null),
      ...all.where((s) => s.id != _savedId || _saved.existsSync()),
    ];
  }

  List<RegularMeeting> get regular => [
    for (final entry in _load()['regular'] as List? ?? const []) ?RegularMeeting.fromJson(entry),
  ];

  void saveRegular(List<RegularMeeting> meetings) => _change((data) => data['regular'] = [for (final m in meetings) m.toJson()]);

  void _change(void Function(Map<String, dynamic> data) edit) {
    final data = _load();
    edit(data);
    data['version'] = 1;
    _writePrivate(_settings, utf8.encode(jsonEncode(data)));
    notifyListeners();
  }

  void _put(CalendarSource source) => _change((data) {
    final all = _sourcesIn(data), at = all.indexWhere((s) => s.id == source.id);
    at < 0 ? all.add(source) : all[at] = source;
    data['sources'] = [for (final s in all) s._toJson()];
  });

  static String _newId() => List.generate(12, (_) => Random.secure().nextInt(36).toRadixString(36)).join();

  /// Remember a copy of a calendar file.
  Future<void> addFile(List<int> bytes, String name) async {
    if (bytes.length > maxLinkedCalendarBytes) throw PlainError('This calendar file is too big.');
    final source = CalendarSource._(_newId(), CalendarKind.file, name, null, null, null);
    final read = await _parse(bytes);
    if (read == null) throw PlainError('The app could not read this calendar file. Choose one that ends in .ics.');
    _writePrivate(_part(source.id, 'ics'), bytes);
    _keep(source, read);
  }

  /// Follow a calendar by its link. Throws a [PlainError] when there is none.
  Future<void> addLink(String text) async {
    final url = calendarLink(text);
    if (url == null) throw PlainError('Paste a link that starts with https:// or webcal://.');
    if (sources.any((s) => s._url == '$url')) throw PlainError('This calendar is already here.');
    final bytes = await _fetch(url);
    final read = await _parse(bytes);
    if (read == null) throw PlainError(_badLink);
    _keep(CalendarSource._(_newId(), CalendarKind.link, read.name ?? url.host, '$url', null, null), read);
  }

  /// Read the Outlook calendar of the account that just signed in.
  Future<void> addOutlook(String? email) async {
    final before = sources.where((s) => s.kind == CalendarKind.outlook).firstOrNull;
    final source = CalendarSource._(before?.id ?? _newId(), CalendarKind.outlook, email == null ? 'Outlook' : 'Outlook ($email)', null, null, null);
    _keep(source, await _read(source));
  }

  Future<void> remove(CalendarSource source) async {
    if (source.kind == CalendarKind.outlook) await MicrosoftAuth.calendar.signOut();
    if (source.id == _savedId && _saved.existsSync()) _saved.deleteSync();
    for (final kind in ['ics', 'json']) {
      final file = _part(source.id, kind);
      if (file.existsSync()) file.deleteSync();
    }
    _change((data) => data['sources'] = [
      for (final s in _sourcesIn(data)) if (s.id != source.id) s._toJson(),
    ]);
  }

  Future<void>? _running;

  /// Read the calendars again that were last read more than [age] ago. Never fails: without a connection
  /// the events from before stay.
  Future<void> refresh({Duration age = const Duration(hours: 1)}) => _running ??= _refresh(age).whenComplete(() => _running = null);

  Future<void> _refresh(Duration age) async {
    try {
      final old = [
        for (final s in sources)
          if (s.updated == null || s.trouble != null || _clock().difference(s.updated!).abs() > age) s,
      ];
      await Future.wait([for (final source in old) _refreshOne(source)]);
    } catch (error) {
      debugPrint('Calendars not read: ${error.runtimeType}');
    }
  }

  Future<void> _refreshOne(CalendarSource source) async {
    String? trouble;
    try {
      final read = await _read(source);
      if (_gone(source)) return;
      return _keep(source, read);
    } on PlainError catch (error) {
      trouble = error.message;
    } catch (error) {
      debugPrint('Calendar not read: ${error.runtimeType}'); // its text could hold the link
      trouble = 'It could not be read. The app still knows the events from before.';
    }
    if (!_gone(source)) _put(source._read(null, trouble));
  }

  bool _gone(CalendarSource source) => !sources.any((s) => s.id == source.id);

  Future<_Read> _read(CalendarSource source) async {
    final now = _clock();
    switch (source.kind) {
      case CalendarKind.outlook:
        final read = await readOutlook(_outlook, now.subtract(_back), now.add(_ahead)).timeout(const Duration(minutes: 2));
        return (events: read.events, cancelled: read.cancelled, name: null);
      case CalendarKind.link:
        return await _parse(await _fetch(Uri.parse(source._url!))) ?? (throw PlainError('There is no calendar at this link now. The app still knows the events from before.'));
      case CalendarKind.file:
        final file = source.id == _savedId ? _saved : _part(source.id, 'ics');
        if (file.lengthSync() > maxLinkedCalendarBytes) throw PlainError('This calendar file is too big.');
        return await _parse(await file.readAsBytes()) ?? (throw PlainError('This calendar file cannot be read.'));
    }
  }

  Future<_Read?> _parse(List<int> bytes) {
    final from = _clock().subtract(_back), to = _clock().add(_ahead);
    return Isolate.run(() {
      try {
        final text = utf8.decode(bytes, allowMalformed: true);
        if (!text.substring(0, min(2000, text.length)).toUpperCase().contains('BEGIN:VCALENDAR')) return null;
        final read = readCalendarEvents(text, from, to);
        final name = RegExp(r'^X-WR-CALNAME(?:;[^:\r\n]*)?:([^\r\n]{1,80})', multiLine: true).firstMatch(text)?[1]?.replaceAll(r'\', '').trim();
        return (events: read.events, cancelled: read.cancelled, name: name == null || name.isEmpty ? null : name);
      } catch (_) {
        return null;
      }
    });
  }

  /// Some calendars only list what is still to come, so what was read before stays. An event that is
  /// called off or moved goes.
  void _keep(CalendarSource source, _Read read) {
    final now = _clock(), first = <String, DateTime>{};
    for (final event in read.events) {
      final known = first[event.uidHash];
      if (known == null || event.start.isBefore(known)) first[event.uidHash] = event.start;
    }
    final events = [
      for (final event in _eventsOf(source.id))
        if (event.end.isBefore(now) &&
            event.end.isAfter(now.subtract(_back)) &&
            !read.cancelled.contains(event.uidHash) &&
            (first[event.uidHash]?.isAfter(event.start) ?? true))
          event,
      ...read.events,
    ];
    _writePrivate(_part(source.id, 'json'), utf8.encode(jsonEncode([for (final event in events) event.toJson()])));
    _put(source._read(now, null));
  }

  List<CalendarMatchCandidate> _eventsOf(String id) {
    try {
      return [for (final entry in jsonDecode(_part(id, 'json').readAsStringSync()) as List) ?CalendarMatchCandidate.fromJson(entry)];
    } catch (_) {
      return [];
    }
  }

  /// Every event known now, each once, also without a connection.
  List<CalendarMatchCandidate> events() {
    final seen = <String>{};
    return [
      for (final source in sources)
        for (final event in _eventsOf(source.id))
          if (seen.add('${event.title}|${event.start.toUtc()}')) event,
    ];
  }

  Future<List<int>> _fetch(Uri first) async {
    final web = _client();
    try {
      return await () async {
        var url = first;
        for (var hop = 0; hop < 6; hop++) {
          final response = await web.send(http.Request('GET', url)..followRedirects = false);
          final next = response.headers['location'];
          if (response.isRedirect || const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
            unawaited(response.stream.drain<void>().catchError((_) {}));
            url = url.resolve(next ?? '');
            if (next == null || url.scheme != 'https') throw PlainError(_badLink);
            continue;
          }
          if (response.statusCode != 200) throw PlainError(_badLink);
          final bytes = BytesBuilder(copy: false);
          await for (final chunk in response.stream) {
            bytes.add(chunk);
            if (bytes.length > maxLinkedCalendarBytes) throw PlainError('This calendar is too big to read.');
          }
          return bytes.takeBytes();
        }
        throw PlainError(_badLink);
      }().timeout(const Duration(seconds: 30));
    } on PlainError {
      rethrow;
    } catch (_) {
      // What the network says has the whole link in it.
      throw PlainError('The calendar did not answer. Check the internet and the link, then try again.');
    } finally {
      web.close();
    }
  }
}

typedef _Read = ({List<CalendarMatchCandidate> events, Set<String> cancelled, String? name});

/// The address in [text], or null when it is not one the app may open: only encrypted ones.
Uri? calendarLink(String text) {
  final url = Uri.tryParse(text.trim().replaceFirst(RegExp(r'^webcals?://', caseSensitive: false), 'https://'));
  return url != null && url.scheme == 'https' && url.host.contains('.') && url.userInfo.isEmpty ? url.removeFragment() : null;
}

/// Readable by this person only, and never half written.
void _writePrivate(File file, List<int> bytes) {
  file.parent.createSync(recursive: true);
  final stage = file.parent.createTempSync('.calendar-'); // made for this person only on Linux and Mac
  try {
    final part = File(p.join(stage.path, 'part'))..writeAsBytesSync(const []);
    // A phone keeps every app's files apart by itself.
    if (Platform.isLinux || Platform.isMacOS) Process.runSync('chmod', ['600', part.path]);
    part.writeAsBytesSync(bytes, flush: true);
    part.renameSync(file.path);
  } finally {
    stage.deleteSync(recursive: true);
  }
}
