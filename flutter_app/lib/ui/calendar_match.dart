import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/calendar_match.dart';
import '../engine/dates.dart';
import '../engine/library.dart';
import '../engine/plain_error.dart';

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

  Future<void> _chooseFile() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final choice = await FilePicker.pickFiles(
        dialogTitle: 'Choose a calendar file',
        type: FileType.custom,
        allowedExtensions: ['ics'],
      );
      if (!mounted || choice.isEmpty) return;
      final path = choice.first.path;
      if (path == null) {
        throw const FormatException('The calendar file could not be opened.');
      }
      final calendar = File(path);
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
              if (_loading) const LinearProgressIndicator(),
              if (_error case final error?)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              if (matches != null) ...[
                if (matches.candidates.isEmpty)
                  const Text('No timed events matched this recording.'),
                if (matches.skippedGroups > 0)
                  Text(
                    '${matches.skippedGroups} calendar entries had unsupported or invalid details.',
                  ),
                for (final candidate in matches.candidates)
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
                      '${candidate.floating ? ' · Device local time' : ''}',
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
