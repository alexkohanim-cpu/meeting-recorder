// Calendars… : what the app may read to name recordings after the meeting they are of.
import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/plain_error.dart';
import '../engine/dates.dart';
import '../engine/title_choice.dart';
import '../sync/calendars.dart';
import '../sync/microsoft_auth.dart';

Future<void> showCalendars(BuildContext context) => showDialog<void>(context: context, builder: (_) => const _CalendarsDialog());

const _days = ['Mondays', 'Tuesdays', 'Wednesdays', 'Thursdays', 'Fridays', 'Saturdays', 'Sundays'];

class _CalendarsDialog extends StatefulWidget {
  const _CalendarsDialog();
  @override
  State<_CalendarsDialog> createState() => _CalendarsDialogState();
}

class _CalendarsDialogState extends State<_CalendarsDialog> {
  final calendars = Calendars.instance;
  String? doing, error;

  @override
  void initState() {
    super.initState();
    unawaited(calendars.refresh());
  }

  Future<void> _try(String what, String failed, Future<void> Function() action) async {
    setState(() {
      doing = what;
      error = null;
    });
    String? problem;
    try {
      await action();
    } catch (e) {
      problem = plainError(failed, e);
    }
    if (mounted) {
      setState(() {
        doing = null;
        error = problem;
      });
    }
  }

  Future<void> _addFile() async {
    final picked = await FilePicker.pickFiles(dialogTitle: 'Choose a calendar file', type: FileType.custom, allowedExtensions: ['ics']);
    final file = picked.firstOrNull;
    if (file?.path == null || !mounted) return;
    await _try('Reading the calendar…', 'The calendar was not added.', () async => calendars.addFile(await File(file!.path!).readAsBytes(), file.name));
  }

  Future<void> _addLink() async {
    final link = await showDialog<String>(context: context, builder: (_) => const _LinkDialog());
    if (link == null || !mounted) return;
    await _try('Reading the calendar…', 'The calendar was not added.', () => calendars.addLink(link));
  }

  Future<void> _addOutlook() => _try('Sign in to Outlook in your browser…', 'Outlook was not added.', () async {
    final auth = MicrosoftAuth.calendar;
    await auth.signIn();
    await calendars.addOutlook(auth.email);
  });

  Future<void> _addRegular() async {
    final meeting = await showDialog<RegularMeeting>(context: context, builder: (_) => const _RegularDialog());
    if (meeting != null) calendars.saveRegular([...calendars.regular, meeting]);
  }

  String _state(CalendarSource source) {
    if (source.trouble case final trouble?) return trouble;
    final at = source.updated?.toLocal();
    return at == null ? 'Not read yet' : 'Read ${shortDate(at)} at ${hour12(at)}';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: calendars,
    builder: (context, _) {
      final theme = Theme.of(context), quiet = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
      final sources = calendars.sources, regular = calendars.regular, busy = doing != null;
      Widget heading(String text) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 4),
        child: Semantics(header: true, child: Text(text, style: theme.textTheme.titleSmall)),
      );
      return AlertDialog(
        title: const Text('Calendars'),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('New recordings are named after your meetings. The app only reads your calendars, and they stay on this device.', style: quiet),
              for (final source in sources)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(source.kind == CalendarKind.link ? Icons.link : Icons.event),
                  title: Text(source.name),
                  subtitle: Text(_state(source), style: source.trouble == null ? null : TextStyle(color: theme.colorScheme.error)),
                  trailing: IconButton(
                    tooltip: 'Remove ${source.name}',
                    icon: const Icon(Icons.close),
                    onPressed: busy ? null : () => _try('Removing…', 'The calendar was not removed.', () => calendars.remove(source)),
                  ),
                ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (MicrosoftAuth.available && !sources.any((s) => s.kind == CalendarKind.outlook))
                  OutlinedButton(onPressed: busy ? null : _addOutlook, child: const Text('Add Outlook')),
                OutlinedButton(onPressed: busy ? null : _addLink, child: const Text('Add a link')),
                OutlinedButton(onPressed: busy ? null : _addFile, child: const Text('Add a file')),
              ]),
              if (doing != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Row(children: [
                    const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                    const SizedBox(width: 12),
                    Expanded(child: Text(doing!)),
                  ]),
                ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Semantics(liveRegion: true, child: Text(error!, style: TextStyle(color: theme.colorScheme.error))),
                ),
              heading('Every week'),
              Text('For meetings that are not in a calendar.', style: quiet),
              for (final (i, meeting) in regular.indexed)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(meeting.name),
                  subtitle: Text('${_days[meeting.weekday - 1]} at ${hour12(DateTime(2000, 1, 1, meeting.minutes ~/ 60, meeting.minutes % 60))}'),
                  trailing: IconButton(
                    tooltip: 'Remove ${meeting.name}',
                    icon: const Icon(Icons.close),
                    onPressed: () => calendars.saveRegular([...regular]..removeAt(i)),
                  ),
                ),
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton(onPressed: _addRegular, child: const Text('Add a weekly meeting')),
              ),
            ]),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
      );
    },
  );
}

class _LinkDialog extends StatefulWidget {
  const _LinkDialog();
  @override
  State<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<_LinkDialog> {
  final link = TextEditingController();
  bool wrong = false;

  @override
  void dispose() {
    link.dispose();
    super.dispose();
  }

  void _done() {
    if (calendarLink(link.text) == null) return setState(() => wrong = true);
    Navigator.pop(context, link.text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Add a calendar link'),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Google Calendar calls it the secret address in iCal format. Outlook calls it the ICS link of a published calendar.'),
          const SizedBox(height: 12),
          TextField(
            controller: link,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(labelText: 'Link', errorText: wrong ? 'Paste a link that starts with https:// or webcal://.' : null, errorMaxLines: 3),
            onSubmitted: (_) => _done(),
          ),
          const SizedBox(height: 12),
          const Text('Anyone with a private link can see that calendar. The app keeps it on this device.'),
        ]),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _done, child: const Text('Add')),
    ],
  );
}

class _RegularDialog extends StatefulWidget {
  const _RegularDialog();
  @override
  State<_RegularDialog> createState() => _RegularDialogState();
}

class _RegularDialogState extends State<_RegularDialog> {
  final name = TextEditingController();
  int day = DateTime.now().weekday;
  TimeOfDay time = const TimeOfDay(hour: 9, minute: 0);

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void _done() {
    final text = name.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isNotEmpty) Navigator.pop(context, RegularMeeting(text, day, time.hour * 60 + time.minute));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Add a weekly meeting'),
    content: SizedBox(
      width: 380,
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            controller: name,
            autofocus: true,
            maxLength: 60,
            decoration: const InputDecoration(labelText: 'Name', hintText: 'Team meeting'),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _done(),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<int>(
            initialValue: day,
            decoration: const InputDecoration(labelText: 'Day'),
            items: [for (final (i, label) in _days.indexed) DropdownMenuItem(value: i + 1, child: Text(label))],
            onChanged: (value) => setState(() => day = value ?? day),
          ),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Starts at'),
            trailing: TextButton(
              onPressed: () async {
                final chosen = await showTimePicker(context: context, initialTime: time);
                if (chosen != null && mounted) setState(() => time = chosen);
              },
              child: Text(hour12(DateTime(2000, 1, 1, time.hour, time.minute))),
            ),
          ),
        ]),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: name.text.trim().isEmpty ? null : _done, child: const Text('Add')),
    ],
  );
}
