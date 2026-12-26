// The Outlook and Teams calendar through Microsoft Graph, read only (Calendars.Read). Only what a title
// needs is asked for: names, times and who is invited, never the text of an invitation or its links.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../engine/calendar_match.dart';
import '../engine/plain_error.dart';

const _host = 'graph.microsoft.com';
const _pages = 40;

/// The events between [from] and [to]. [cancelled] holds the ones called off or declined.
Future<({List<CalendarMatchCandidate> events, Set<String> cancelled})> readOutlook(
  Future<String> Function({bool refresh}) token,
  DateTime from,
  DateTime to, {
  http.Client? client,
}) async {
  final web = client ?? http.Client();
  final events = <CalendarMatchCandidate>[];
  final cancelled = <String>{};
  Uri? url = Uri.https(_host, '/v1.0/me/calendarView', {
    'startDateTime': from.toUtc().toIso8601String(),
    'endDateTime': to.toUtc().toIso8601String(),
    r'$select': 'iCalUId,subject,start,end,isAllDay,isCancelled,showAs,type,organizer,attendees,responseStatus',
    r'$orderby': 'start/dateTime',
    r'$top': '200',
  });
  try {
    var refreshed = false;
    for (var page = 0; url != null && page < _pages;) {
      final response = await web
          .get(url, headers: {
            'Authorization': 'Bearer ${await token(refresh: refreshed)}',
            'Prefer': 'outlook.timezone="UTC"',
          })
          .timeout(const Duration(seconds: 30));
      if (response.statusCode == 401 && !refreshed) {
        refreshed = true;
        continue;
      }
      if (response.statusCode == 401 || response.statusCode == 403) {
        throw PlainError('Outlook did not let the app read the calendar. Remove it here and sign in again, or ask the people who manage your account.');
      }
      if (response.statusCode != 200) throw http.ClientException('Outlook answered ${response.statusCode}');
      final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      for (final entry in data['value'] as List? ?? const []) {
        final event = _event(entry as Map);
        if (event == null) continue;
        if (entry['isCancelled'] == true || (entry['responseStatus'] as Map?)?['response'] == 'declined') {
          cancelled.add(event.uidHash);
        } else {
          events.add(event);
        }
      }
      refreshed = false;
      page++;
      final next = Uri.tryParse('${data['@odata.nextLink'] ?? ''}');
      // The key goes to Microsoft and nowhere else.
      url = next != null && next.scheme == 'https' && next.host == _host ? next : null;
    }
  } finally {
    if (client == null) web.close();
  }
  return (events: events, cancelled: cancelled);
}

CalendarMatchCandidate? _event(Map entry) {
  if (entry['isAllDay'] == true) return null;
  final title = '${entry['subject'] ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim();
  final start = _time(entry['start']), end = _time(entry['end']), id = entry['iCalUId'];
  if (title.isEmpty || start == null || end == null || id is! String || end.isBefore(start)) return null;
  String? name(Object? who) {
    final said = who is Map && who['emailAddress'] is Map ? (who['emailAddress'] as Map)['name'] : null;
    return said is String && said.trim().isNotEmpty && !said.contains('@') ? said.trim() : null;
  }

  return CalendarMatchCandidate(
    uidHash: sha256.convert(utf8.encode(id)).toString(),
    title: String.fromCharCodes(title.runes.take(200)),
    start: start,
    end: end,
    originalStart: start,
    seriesLabel: const {'occurrence', 'exception'}.contains(entry['type']) ? title : null,
    free: entry['showAs'] == 'free',
    people: {
      ?name(entry['organizer']),
      for (final who in (entry['attendees'] as List? ?? const []).take(200)) ?name(who),
    }.toList(),
  );
}

DateTime? _time(Object? value) {
  final text = value is Map ? value['dateTime'] : null;
  if (text is! String) return null;
  return DateTime.tryParse(text.endsWith('Z') ? text : '${text}Z');
}
