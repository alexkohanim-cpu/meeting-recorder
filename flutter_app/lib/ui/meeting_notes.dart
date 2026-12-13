import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/library.dart';
import '../engine/meeting_notes.dart';
import '../engine/naming.dart' show render;

Future<void> showMeetingNotes(
  BuildContext context, {
  required Meeting meeting,
  required void Function(double) playFrom,
  required VoidCallback onChanged,
}) async {
  final at = await showDialog<double>(
    context: context,
    builder: (_) => _NotesDialog(meeting: meeting, onChanged: onChanged),
  );
  if (at != null && context.mounted) playFrom(at);
}

class _NotesDialog extends StatefulWidget {
  const _NotesDialog({required this.meeting, required this.onChanged});

  final Meeting meeting;
  final VoidCallback onChanged;

  @override
  State<_NotesDialog> createState() => _NotesDialogState();
}

class _NotesDialogState extends State<_NotesDialog> {
  late Meeting meeting = widget.meeting;
  late MeetingNotes? notes = readMeetingNotes(meeting);
  late MeetingNotesTemplate template =
      notes?.template ?? MeetingNotesTemplate.general;
  String? message;

  Meeting? _currentMeeting() => readMeeting(Directory(meeting.folder));

  void _save(Meeting current, MeetingNotes updated) {
    if (current.working != null || workingOn(current.folder) != null) {
      setState(() => message = 'Wait for the transcript to finish updating.');
      return;
    }
    try {
      saveMeetingNotes(current, updated);
      setState(() {
        notes = updated;
        meeting = current;
        message = null;
      });
      widget.onChanged();
    } catch (_) {
      setState(
        () => message =
            'Could not save meeting notes. Try opening the meeting again.',
      );
    }
  }

  void _generate() {
    final current = _currentMeeting();
    if (current == null || current.working != null || current.turns.isEmpty) {
      setState(() => message = 'Open a finished transcript to generate notes.');
      return;
    }
    _save(
      current,
      generateMeetingNotes(
        current,
        template: template,
        previous: readMeetingNotes(current),
      ),
    );
  }

  void _applyTitle(String suggested) {
    final current = _currentMeeting();
    if (current == null || current.working != null || current.turns.isEmpty) {
      setState(
        () => message = 'Open a finished transcript to change the title.',
      );
      return;
    }
    final saved = readMeetingNotes(current);
    if (saved == null ||
        saved.isStale(current) ||
        saved.suggestedTitle != suggested) {
      setState(
        () => message = 'Regenerate the notes to refresh the title suggestion.',
      );
      return;
    }
    // Another view or device may have already renamed the meeting since this dialog opened.
    if (current.title != meeting.title) {
      setState(() {
        meeting = current;
        message = 'The meeting title changed. Review the current title before applying the suggestion.';
      });
      return;
    }
    try {
      setTitle(current, suggested);
      render(current.folder);
      setState(() {
        meeting = _currentMeeting() ?? current;
        message = 'Meeting title updated.';
      });
      widget.onChanged();
    } catch (_) {
      setState(() => message = 'Could not update the meeting title.');
    }
  }

  void _updateExcerpt(
    String id,
    MeetingNoteExcerpt Function(MeetingNoteExcerpt) update, {
    bool requireCurrentSource = false,
  }) {
    final current = _currentMeeting();
    final saved = current == null ? null : readMeetingNotes(current);
    if (current == null ||
        saved == null ||
        !saved.excerpts.any((entry) => entry.id == id)) {
      setState(
        () => message =
            'These notes changed. Open them again to continue editing.',
      );
      return;
    }
    final original = saved.excerpts.firstWhere((entry) => entry.id == id);
    if (requireCurrentSource &&
        (saved.isStale(current) || !original.hasSource)) {
      setState(
        () =>
            message = 'Regenerate the notes before confirming this follow-up.',
      );
      return;
    }
    _save(
      current,
      saved.copyWith(
        excerpts: [
          for (final entry in saved.excerpts)
            if (entry.id == id) update(entry) else entry,
        ],
      ),
    );
  }

  Future<String?> _editText(String label, String before) {
    var text = before;
    return showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(label),
        content: SizedBox(
          width: 520,
          child: TextFormField(
            autofocus: true,
            initialValue: before,
            maxLines: 5,
            onChanged: (value) => text = value,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _editExcerpt(MeetingNoteExcerpt excerpt) async {
    final value = await _editText('Edit note', excerpt.text);
    if (!mounted || value == null || value.isEmpty || value == excerpt.text) {
      return;
    }
    _updateExcerpt(excerpt.id, (entry) => entry.copyWith(editedText: value));
  }

  Future<void> _editPersonalNotes() async {
    final value = await _editText('My notes', notes?.personalNotes ?? '');
    if (!mounted || value == null) return;
    final current = _currentMeeting();
    final saved = current == null ? null : readMeetingNotes(current);
    if (current != null && saved != null) {
      _save(current, saved.copyWith(personalNotes: value));
    }
  }

  Future<void> _copy() async {
    final current = _currentMeeting() ?? meeting;
    final saved = readMeetingNotes(current) ?? notes;
    if (saved == null) return;
    await Clipboard.setData(
      ClipboardData(text: exportMeetingNotes(current, saved)),
    );
    if (mounted) setState(() => message = 'Recap copied.');
  }

  Widget _excerpt(MeetingNoteExcerpt excerpt, {required bool stale}) {
    final canOpen = excerpt.hasSource && !stale;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(excerpt.text),
          if (excerpt.editedText != null)
            Text('Transcript: ${excerpt.sourceText}'),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            children: [
              if (excerpt.hasSource)
                TextButton.icon(
                  onPressed: canOpen
                      ? () => Navigator.pop(context, excerpt.start)
                      : null,
                  icon: Icon(
                    meeting.playable == null
                        ? Icons.article_outlined
                        : Icons.play_arrow,
                  ),
                  label: Text(clock(excerpt.start)),
                )
              else
                const Text('Source changed'),
              if (excerpt.speaker != null) Text(excerpt.speaker!),
              TextButton(
                onPressed: () => _editExcerpt(excerpt),
                child: const Text('Edit'),
              ),
              if (excerpt.kind == MeetingNoteKind.action)
                FilterChip(
                  label: const Text('Confirmed follow-up'),
                  selected: excerpt.approved,
                  onSelected: stale || !excerpt.hasSource
                      ? null
                      : (confirmed) => _updateExcerpt(
                          excerpt.id,
                          (entry) => entry.copyWith(approved: confirmed),
                          requireCurrentSource: confirmed,
                        ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = notes;
    final stale = current?.isStale(meeting) ?? false;
    final heading = Theme.of(context).textTheme.titleSmall;
    return AlertDialog(
      title: const Text('Meeting notes'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                meeting.title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('Template'),
                  DropdownButton<MeetingNotesTemplate>(
                    value: template,
                    items: [
                      for (final item in MeetingNotesTemplate.values)
                        DropdownMenuItem(value: item, child: Text(item.label)),
                    ],
                    onChanged: (item) {
                      if (item != null) setState(() => template = item);
                    },
                  ),
                  FilledButton(
                    onPressed: meeting.turns.isEmpty ? null : _generate,
                    child: Text(
                      current == null ? 'Generate notes' : 'Regenerate',
                    ),
                  ),
                ],
              ),
              if (message != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Semantics(liveRegion: true, child: Text(message!)),
                ),
              if (current == null)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: Text(
                    'Pick out key passages and suggest a title from the transcript.',
                  ),
                )
              else ...[
                if (stale)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(
                      'The transcript has changed. Regenerate to refresh playback links.',
                    ),
                  ),
                if (current.suggestedTitle case final String suggested
                    when suggested != meeting.title)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Suggested title'),
                      subtitle: Text(suggested),
                      trailing: TextButton(
                        onPressed: stale ? null : () => _applyTitle(suggested),
                        child: const Text('Use title'),
                      ),
                    ),
                  ),
                if (current.excerpts.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text('No passages were clear enough to excerpt.'),
                  ),
                for (final kind in MeetingNoteKind.values)
                  if (current.excerpts.any((entry) => entry.kind == kind)) ...[
                    const SizedBox(height: 12),
                    Text(kind.label, style: heading),
                    const SizedBox(height: 4),
                    for (final entry in current.excerpts.where(
                      (entry) => entry.kind == kind,
                    ))
                      _excerpt(entry, stale: stale),
                  ],
                const SizedBox(height: 12),
                Text('My notes', style: heading),
                if (current.personalNotes.isNotEmpty)
                  SelectableText(current.personalNotes),
                TextButton(
                  onPressed: _editPersonalNotes,
                  child: Text(
                    current.personalNotes.isEmpty
                        ? 'Add notes'
                        : 'Edit my notes',
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (current != null)
          TextButton(onPressed: _copy, child: const Text('Copy recap')),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
