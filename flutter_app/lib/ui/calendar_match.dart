import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../engine/calendar_match.dart';
import '../engine/dates.dart';
import '../engine/library.dart';
import '../engine/plain_error.dart';
import '../engine/title_choice.dart' show eventsAt;
import '../engine/voices.dart' show Places;
import '../sync/calendars.dart';

Future<void> showCalendarMatch(
  BuildContext context, {
  required Meeting meeting,
  required Future<void> Function() onChanged,
}) => showDialog<void>(
  context: context,
  builder: (_) => _CalendarDialog(meeting: meeting, onChanged: onChanged),
);

class _CalendarDialog extends StatefulWidget {
  const _CalendarDialog({required this.meeting, required this.onChanged});

  final Meeting meeting;
  final Future<void> Function() onChanged;

  @override
  State<_CalendarDialog> createState() => _CalendarDialogState();
}

class _CalendarDialogState extends State<_CalendarDialog> {
  late final CalendarCaptureTime _capture = calendarCaptureTime(widget.meeting);
  CalendarMatches? _matches;
  CalendarMatchCandidate? _selection;
  bool _useSeries = false;
  bool _loading = false;
  String? _error;

  /// From the calendars the app reads by itself.
  List<CalendarMatchCandidate> _remembered = const [];
  List<int>? _openedCalendar;
  bool _usingSavedCalendar = false;
  File get _savedCalendar =>
      File(p.join(Places.configDir, 'match-calendar.ics'));

  @override
  void initState() {
    super.initState();
    _remembered = eventsAt(widget.meeting, Calendars.instance.events());
    if (_savedCalendar.existsSync()) {
      _loadCalendar(() async => _savedCalendar, saved: true);
    }
  }

  Future<void> _chooseFile() => _loadCalendar(() async {
    final choice = await FilePicker.pickFiles(
      dialogTitle: 'Choose a calendar file',
      type: FileType.custom,
      allowedExtensions: ['ics'],
    );
    if (choice.isEmpty) return null;
    final path = choice.first.path;
    if (path == null) {
      throw const FormatException('The calendar file could not be opened.');
    }
    return File(path);
  });

  Future<void> _loadCalendar(
    Future<File?> Function() open, {
    bool saved = false,
  }) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final calendar = await open();
      if (!mounted || calendar == null) return;
      if (await calendar.length() > maxCalendarMatchBytes) {
        throw const FormatException('Choose a calendar file under 4 MB.');
      }
      final bytes = await calendar
          .openRead(0, maxCalendarMatchBytes + 1)
          .fold<List<int>>(<int>[], (output, chunk) => output..addAll(chunk));
      if (bytes.length > maxCalendarMatchBytes) {
        throw const FormatException('Choose a calendar file under 4 MB.');
      }
      final matches = await compute(_matchBytes, (bytes, _capture.instant));
      if (!mounted) return;
      setState(() {
        _matches = matches;
        _selection = null;
        _useSeries = false;
        _openedCalendar = bytes;
        _usingSavedCalendar = saved;
      });
    } on Exception {
      if (mounted) {
        setState(
          () => _error = 'Could not read that calendar. Choose a valid .ics file under 4 MB.',
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _rememberCalendar() async {
    final bytes = _openedCalendar;
    if (bytes == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    Directory? staging;
    try {
      final target = _savedCalendar;
      await target.parent.create(recursive: true);
      staging = await target.parent.createTemp('.calendar-');
      final staged = File(p.join(staging.path, 'calendar.ics'));
      await staged.writeAsBytes(bytes, flush: true);
      await staged.rename(target.path);
      if (mounted) setState(() => _usingSavedCalendar = true);
    } on FileSystemException {
      if (mounted) {
        setState(() => _error = 'Could not save the calendar on this device.');
      }
    } finally {
      try {
        await staging?.delete(recursive: true);
      } on FileSystemException {
        // A staged copy is outside the meetings library.
      }
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _forgetCalendar() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final saved = _savedCalendar;
      if (await saved.exists()) await saved.delete();
      if (mounted) {
        setState(() {
          if (_usingSavedCalendar) {
            _matches = null;
            _selection = null;
            _openedCalendar = null;
            _useSeries = false;
          }
          _usingSavedCalendar = false;
        });
      }
    } on FileSystemException {
      if (mounted) {
        setState(() => _error = 'Could not remove the saved calendar.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _change(void Function() action, {bool close = false}) async {
    try {
      action();
      await widget.onChanged();
      if (!mounted) return;
      if (close) {
        Navigator.of(context).pop();
      } else {
        setState(() => _error = null);
      }
    } on StateError catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on Exception catch (error) {
      final problem = plainError('The match was not saved.', error);
      if (mounted) setState(() => _error = problem);
    }
  }

  @override
  Widget build(BuildContext context) {
    final link = readCalendarLink(widget.meeting);
    final matches = _matches;
    final selected = _selection;
    final opened = matches?.candidates ?? const <CalendarMatchCandidate>[];
    final candidates = [
      ...opened,
      for (final event in _remembered)
        if (!opened.any((o) => o.title == event.title && o.start.isAtSameMomentAs(event.start))) event,
    ];
    final announced = {
      for (final candidate in candidates)
        if (matchesSpokenIntroduction(widget.meeting, candidate)) candidate,
    };
    return AlertDialog(
      title: const Text('Match calendar event'),
      content: SizedBox(
        width: 530,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (link != null) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.event_available),
                  title: Text(link.title),
                  subtitle: Text(_displayTime(link.occurrenceStart)),
                ),
                Wrap(
                  children: [
                    TextButton(
                      onPressed: () => _change(
                        () => useCalendarEventTitle(widget.meeting, link),
                        close: true,
                      ),
                      child: const Text('Use event title'),
                    ),
                    TextButton(
                      onPressed: () =>
                          _change(() => removeCalendarLink(widget.meeting)),
                      child: const Text('Remove link'),
                    ),
                  ],
                ),
                const Divider(),
              ],
              Text('Recording started ${_displayTime(_capture.instant)}.'),
              if (_capture.estimated)
                const Text(
                  'This older recording uses the time on this device. Check it before linking.',
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _loading ? null : _chooseFile,
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Choose .ics file'),
                ),
              ),
              if (_usingSavedCalendar)
                const Text('Using the calendar saved on this device.'),
              if (_openedCalendar != null && !_usingSavedCalendar)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _loading ? null : _rememberCalendar,
                    child: const Text('Remember calendar on this device'),
                  ),
                ),
              if (_savedCalendar.existsSync())
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _loading ? null : _forgetCalendar,
                    child: const Text('Forget saved calendar'),
                  ),
                ),
              if (_loading) const LinearProgressIndicator(),
              if (_error case final error?)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              if (matches != null || candidates.isNotEmpty) ...[
                if (candidates.isEmpty)
                  const Text('No timed events matched this recording.'),
                if ((matches?.skippedGroups ?? 0) > 0)
                  Text(
                    '${matches!.skippedGroups} calendar entries had unsupported or invalid details.',
                  ),
                for (final candidate in [
                  ...candidates.where(announced.contains),
                  ...candidates.where(
                    (candidate) => !announced.contains(candidate),
                  ),
                ])
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    selected: identical(selected, candidate),
                    leading: Icon(
                      identical(selected, candidate)
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                    ),
                    title: Text(candidate.title),
                    subtitle: Text(
                      '${_displayTime(candidate.start)}'
                      '${candidate.floating ? ' · Device local time' : ''}'
                      '${announced.contains(candidate) ? '\nMatches an opening announcement' : ''}',
                    ),
                    onTap: () => setState(() {
                      _selection = candidate;
                      _useSeries = false;
                    }),
                  ),
              ],
              if (selected?.seriesLabel != null)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Group by this calendar series'),
                  subtitle: const Text(
                    'A manually named series takes priority.',
                  ),
                  value: _useSeries,
                  onChanged: (value) =>
                      setState(() => _useSeries = value ?? false),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        if (selected != null)
          FilledButton(
            onPressed: _loading
                ? null
                : () => _change(
                    () => saveCalendarLink(
                      widget.meeting,
                      selected,
                      useSeries: _useSeries,
                    ),
                  ),
            child: const Text('Link event'),
          ),
      ],
    );
  }
}

CalendarMatches _matchBytes((List<int>, DateTime) args) =>
    matchCalendar(utf8.decode(args.$1), args.$2);

String _displayTime(DateTime instant) {
  final local = instant.toLocal();
  return '${shortDate(local)} at ${hour12(local)}';
}
