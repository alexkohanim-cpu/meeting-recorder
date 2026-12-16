import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/library.dart';
import '../engine/local_recap.dart';
import '../engine/meeting_notes.dart';

class MeetingSummary extends StatefulWidget {
  const MeetingSummary({
    super.key,
    required this.meeting,
    required this.onChanged,
    required this.onOpenSource,
    required this.canEdit,
  });

  final Meeting meeting;
  final VoidCallback onChanged;
  final ValueChanged<double> onOpenSource;
  final bool canEdit;

  @override
  State<MeetingSummary> createState() => _MeetingSummaryState();
}

class _MeetingSummaryState extends State<MeetingSummary> {
  late Meeting meeting = widget.meeting;
  late MeetingNotes? notes = readMeetingNotes(meeting);
  late MeetingNotesTemplate template =
      notes?.template ?? MeetingNotesTemplate.general;
  String? message;
  bool? _stale;
  LocalRecap? _runner;
  String? _progress;

  @override
  void dispose() {
    _runner?.cancel();
    super.dispose();
  }

  void _cancel() {
    _runner?.cancel();
    _runner = null;
    _progress = null;
  }

  Future<void> _summarizeLocally() async {
    final current = _currentMeeting();
    final runner = LocalRecap.configured();
    if (runner == null ||
        current == null ||
        !widget.canEdit ||
        current.working != null ||
        current.turns.isEmpty ||
        _runner != null) {
      return;
    }
    final previous = readMeetingNotes(current);
    setState(() {
      _runner = runner;
      message = null;
      _progress = 'Starting local model…';
    });
    try {
      final result = await runner.summarize(current, previous, (step, total) {
        if (mounted && _runner == runner) {
          setState(
            () => _progress = 'Summarizing on this device · $step of $total',
          );
        }
      });
      if (!mounted || _runner != runner) return;
      final fresh = _currentMeeting();
      if (fresh == null ||
          fresh.folder != current.folder ||
          result.isStale(fresh)) {
        setState(
          () => message = 'The transcript changed. Run the summary again.',
        );
        return;
      }
      _save(fresh, result, checkPrevious: true, previous: previous);
    } catch (_) {
      if (mounted && _runner == runner) {
        setState(
          () => message = 'Could not verify a local recap. Your notes are unchanged. Try the quick summary.',
        );
      }
    } finally {
      if (mounted && _runner == runner) {
        setState(() {
          _runner = null;
          _progress = null;
        });
      }
    }
  }

  @override
  void didUpdateWidget(MeetingSummary old) {
    super.didUpdateWidget(old);
    if (identical(old.meeting, widget.meeting)) return;
    if (old.meeting.folder != widget.meeting.folder) {
      _cancel();
      message = null;
    }
    meeting = widget.meeting;
    notes = readMeetingNotes(meeting);
    _stale = null;
  }

  Meeting? _currentMeeting() => readMeeting(Directory(meeting.folder));

  void _save(
    Meeting current,
    MeetingNotes updated, {
    bool checkPrevious = false,
    MeetingNotes? previous,
  }) {
    if (!widget.canEdit ||
        current.working != null ||
        workingOn(current.folder) != null) {
      setState(() => message = 'Wait for the transcript to finish updating.');
      return;
    }
    try {
      saveMeetingNotes(
        current,
        updated,
        checkPrevious: checkPrevious,
        previous: previous,
      );
      setState(() {
        notes = updated;
        _stale = null;
        meeting = _currentMeeting() ?? current;
        message = checkPrevious ? 'On-device summary saved.' : null;
      });
      widget.onChanged();
    } on RecapChanged {
      setState(() {
        notes = readMeetingNotes(current);
        _stale = null;
        message = 'Notes changed during generation. Kept the newer edits.';
      });
    } catch (_) {
      setState(
        () => message =
            'Could not save meeting notes. Try opening the meeting again.',
      );
    }
  }

  void _generate() {
    final current = _currentMeeting();
    if (!widget.canEdit ||
        current == null ||
        current.working != null ||
        current.turns.isEmpty) {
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
          if (excerpt.text != excerpt.sourceText)
            ExpansionTile(
              title: const Text('Original wording'),
              children: [SelectableText(excerpt.sourceText)],
            ),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            children: [
              if (excerpt.hasSource)
                TextButton.icon(
                  onPressed: canOpen
                      ? () => widget.onOpenSource(excerpt.start)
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
              if (excerpt.hasSource)
                for (final at in excerpt.relatedStarts)
                  TextButton(
                    onPressed: canOpen ? () => widget.onOpenSource(at) : null,
                    child: Text(clock(at)),
                  ),
              if (excerpt.speaker != null) Text(excerpt.speaker!),
              TextButton(
                onPressed: widget.canEdit ? () => _editExcerpt(excerpt) : null,
                child: const Text('Edit'),
              ),
              if (excerpt.kind == MeetingNoteKind.action)
                FilterChip(
                  label: const Text('Track follow-up'),
                  selected: excerpt.approved,
                  onSelected: !widget.canEdit || stale || !excerpt.hasSource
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
    final stale = _stale ??= current?.isStale(meeting) ?? false;
    final theme = Theme.of(context);
    final highlights = current?.highlights ?? const <MeetingNoteExcerpt>[];
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 36),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_runner != null) ...[
              const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              Text(_progress!),
              TextButton(
                onPressed: () => setState(_cancel),
                child: const Text('Cancel'),
              ),
            ] else if (LocalRecap.configured() != null)
              FilledButton.icon(
                icon: const Icon(Icons.auto_awesome),
                onPressed: !widget.canEdit || meeting.turns.isEmpty
                    ? null
                    : _summarizeLocally,
                label: const Text('Summarize on device'),
              ),
            if (current == null)
              FilledButton.icon(
                icon: const Icon(Icons.notes),
                onPressed:
                    _runner != null || !widget.canEdit || meeting.turns.isEmpty
                    ? null
                    : _generate,
                label: Text(
                  LocalRecap.configured() == null
                      ? 'Generate summary'
                      : 'Quick summary',
                ),
              )
            else ...[
              OutlinedButton.icon(
                icon: const Icon(Icons.copy, size: 18),
                onPressed: _copy,
                label: const Text('Copy summary'),
              ),
              TextButton(
                onPressed: widget.canEdit && _runner == null ? _generate : null,
                child: Text(
                  LocalRecap.configured() == null
                      ? 'Update summary'
                      : 'Quick summary',
                ),
              ),
            ],
            PopupMenuButton<MeetingNotesTemplate>(
              tooltip: 'Summary template',
              enabled: widget.canEdit,
              initialValue: template,
              onSelected: (value) => setState(() => template = value),
              itemBuilder: (_) => [
                for (final option in MeetingNotesTemplate.values)
                  PopupMenuItem(value: option, child: Text(option.label)),
              ],
              child: IgnorePointer(
                child: TextButton.icon(
                  icon: const Icon(Icons.tune, size: 18),
                  onPressed: () {},
                  label: Text(
                    template == MeetingNotesTemplate.general
                        ? 'Template'
                        : template.label,
                  ),
                ),
              ),
            ),
          ],
        ),
        if (message != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Semantics(liveRegion: true, child: Text(message!)),
          ),
        if (current == null)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text('Generate a recap from this meeting’s transcript.'),
          )
        else ...[
          if (stale)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text(
                'The transcript changed. Update the summary to refresh its source links.',
              ),
            ),
          Text(meeting.title, style: theme.textTheme.titleLarge),
          if (current.excerpts.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('No clear passages were available to summarize.'),
            ),
          if (highlights.isNotEmpty) ...[
            const Divider(height: 28),
            Text('At a glance', style: theme.textTheme.titleMedium),
            for (final entry in highlights) ...[
              Text(
                entry.kind.label,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
              _excerpt(entry, stale: stale),
            ],
          ],
          for (final kind in MeetingNoteKind.values)
            if (current.excerpts.any(
              (entry) => entry.kind == kind && !highlights.contains(entry),
            )) ...[
              const Divider(height: 28),
              Text(kind.label, style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              for (final entry in current.excerpts.where(
                (entry) => entry.kind == kind && !highlights.contains(entry),
              ))
                _excerpt(entry, stale: stale),
            ],
          const Divider(height: 28),
          Text('My notes', style: theme.textTheme.titleMedium),
          if (current.personalNotes.isNotEmpty)
            SelectableText(current.personalNotes),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: widget.canEdit ? _editPersonalNotes : null,
              child: Text(
                current.personalNotes.isEmpty ? 'Add notes' : 'Edit my notes',
              ),
            ),
          ),
        ],
      ],
    );
  }
}
