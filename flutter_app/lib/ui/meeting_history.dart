import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/dates.dart';
import '../engine/library.dart';
import '../engine/meeting_answers.dart';
import '../engine/meeting_history.dart';
import '../engine/meeting_notes.dart';

Future<void> showMeetingHistory(
  BuildContext context, {
  required Meeting current,
  required List<Meeting> meetings,
  required Future<void> Function() onChanged,
  required void Function(Meeting, double?) openMeeting,
}) async {
  final result = await showDialog<(Meeting, double?)>(
    context: context,
    builder: (_) => _HistoryDialog(
      current: current,
      meetings: meetings,
      onChanged: onChanged,
    ),
  );
  if (result != null && context.mounted) openMeeting(result.$1, result.$2);
}

Future<void> showLibraryReference(
  BuildContext context, {
  required List<Meeting> meetings,
  required void Function(Meeting, double) openPassage,
}) async {
  final result = await showDialog<TranscriptReference>(
    context: context,
    builder: (_) => _ReferenceDialog(meetings),
  );
  if (result != null && context.mounted) {
    openPassage(result.meeting, result.start);
  }
}

class _HistoryDialog extends StatefulWidget {
  const _HistoryDialog({
    required this.current,
    required this.meetings,
    required this.onChanged,
  });

  final Meeting current;
  final List<Meeting> meetings;
  final Future<void> Function() onChanged;

  @override
  State<_HistoryDialog> createState() => _HistoryDialogState();
}

class _HistoryDialogState extends State<_HistoryDialog> {
  late final TextEditingController _series;
  bool _showLibrary = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _series = TextEditingController(
      text: readMeetingHistory(widget.current).series,
    );
  }

  @override
  void dispose() {
    _series.dispose();
    super.dispose();
  }

  Future<void> _update(void Function() write) async {
    try {
      write();
      setState(() => _error = null);
      await widget.onChanged();
    } on Exception {
      if (mounted) {
        setState(
          () => _error =
              'The meeting could not be saved. Reopen the list and try again.',
        );
      }
    } on StateError catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final history = readMeetingHistory(widget.current);
    final seriesLabel = meetingSeriesLabel(widget.current);
    final previous = previousSeriesMeetings(widget.current, widget.meetings);
    final seriesMeetings = [widget.current, ...previous];
    final candidates = meetingFollowUps(
      _showLibrary || history.carryovers.isNotEmpty
          ? widget.meetings
          : seriesMeetings,
    );
    final seriesFolders = seriesMeetings
        .map((meeting) => meeting.folder)
        .toSet();
    final items = _showLibrary
        ? candidates
        : candidates.where(
            (item) =>
                seriesFolders.contains(item.meeting.folder) ||
                history.includes(item.source, candidates),
          );
    final hasItems = items.isNotEmpty;
    final last = previous.firstOrNull;
    final lastRecap = last == null ? null : readMeetingNotes(last);
    final overview =
        last == null || lastRecap == null || lastRecap.isStale(last)
        ? null
        : lastRecap.excerpts
              .where((entry) => entry.kind == MeetingNoteKind.overview)
              .firstOrNull;
    return AlertDialog(
      title: const Text('Meeting series and follow-ups'),
      content: SizedBox(
        width: 620,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _series,
                      decoration: const InputDecoration(
                        labelText: 'Meeting series',
                        helperText:
                            'Use the same series name for recurring meetings.',
                      ),
                      onSubmitted: (_) => unawaited(
                        _update(
                          () => setMeetingSeries(widget.current, _series.text),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  TextButton(
                    onPressed: () => _update(
                      () => setMeetingSeries(widget.current, _series.text),
                    ),
                    child: const Text('Save series'),
                  ),
                ],
              ),
              if (history.series.isEmpty && seriesLabel != null)
                Text('Linked calendar series: $seriesLabel'),
              if (last != null) ...[
                const SizedBox(height: 16),
                Text(
                  'Last meeting',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(last.title),
                  subtitle: Text(
                    overview == null
                        ? shortDate(last.started)
                        : '${shortDate(last.started)}\n${overview.text}',
                  ),
                  trailing: const Icon(Icons.arrow_forward),
                  onTap: () => Navigator.pop(context, (
                    last,
                    overview?.hasSource == true ? overview?.start : null,
                  )),
                ),
              ] else if (seriesLabel != null) ...[
                const SizedBox(height: 16),
                const Text('No earlier meetings in this series.'),
              ],
              if (_error case final error?) ...[
                const SizedBox(height: 8),
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              const SizedBox(height: 16),
              Text(
                'Follow-ups',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Show follow-ups from all meetings'),
                value: _showLibrary,
                onChanged: (value) => setState(() => _showLibrary = value),
              ),
              if (!hasItems)
                const Text(
                  'Approved follow-ups from meeting recaps will appear here.',
                ),
              for (final item in items) _followUp(item, history, candidates),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }

  Widget _followUp(
    MeetingFollowUp item,
    MeetingHistory current,
    List<MeetingFollowUp> all,
  ) {
    final carried = current.includes(item.source, all);
    final canCarry =
        !item.completed &&
        item.sourceCurrent &&
        !carried &&
        item.meeting.started.isBefore(widget.current.started);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CheckboxListTile(
          value: item.completed,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          onChanged: (value) =>
              _update(() => setFollowUpCompleted(item, value ?? false)),
          title: Text(item.excerpt.text),
          subtitle: Text(_sourceLabel(item.meeting)),
        ),
        Wrap(
          spacing: 8,
          children: [
            if (item.sourceCurrent)
              TextButton.icon(
                onPressed: () =>
                    Navigator.pop(context, (item.meeting, item.excerpt.start)),
                icon: const Icon(Icons.play_arrow),
                label: Text('Source ${clock(item.excerpt.start)}'),
              )
            else
              TextButton(
                onPressed: () =>
                    Navigator.pop(context, (item.meeting, null as double?)),
                child: const Text('Open meeting to review source'),
              ),
            if (canCarry)
              TextButton(
                onPressed: () =>
                    _update(() => carryFollowUp(widget.current, item)),
                child: const Text('Carry into this meeting'),
              ),
            if (carried) const Chip(label: Text('Carried into this meeting')),
          ],
        ),
        const Divider(),
      ],
    );
  }
}

class _ReferenceDialog extends StatefulWidget {
  const _ReferenceDialog(this.meetings);

  final List<Meeting> meetings;

  @override
  State<_ReferenceDialog> createState() => _ReferenceDialogState();
}

class _ReferenceDialogState extends State<_ReferenceDialog> {
  final _query = TextEditingController();
  MeetingQuestionAnswer? _result;
  bool _searching = false;
  bool _searchError = false;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    if (_searching || _query.text.trim().isEmpty) return;
    setState(() {
      _searching = true;
      _searchError = false;
    });
    try {
      final result = await compute(_answerQuestion, (
        widget.meetings,
        _query.text,
      ));
      if (mounted) setState(() => _result = result);
    } on Exception {
      if (mounted) setState(() => _searchError = true);
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  String _answerHeading(MeetingAnswerKind kind) => switch (kind) {
    MeetingAnswerKind.decision => 'Decisions recorded in the transcript',
    MeetingAnswerKind.decisionDate =>
      'Meetings where the decision was recorded',
    MeetingAnswerKind.deadline => 'Timing stated in the transcript',
    MeetingAnswerKind.followUp => 'Follow-ups stated in the transcript',
    MeetingAnswerKind.attribution =>
      'Confirmed speakers who mentioned the topic',
    MeetingAnswerKind.discussion => 'What the transcripts say',
  };

  Widget _relatedPassage(TranscriptReference hit) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(hit.quote, maxLines: 4, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${_sourceLabel(hit.meeting)} · ${hit.speaker} · ${clock(hit.start)}',
      ),
      trailing: const Icon(Icons.play_arrow),
      onTap: () => Navigator.pop(context, hit),
    );
  }

  Widget _citation(MeetingAnswerCitation citation, int index) {
    final hit = citation.reference;
    final speaker = citation.confirmedSpeaker;
    final excerpt = '“${citation.excerpt}”';
    final label = speaker == null ? excerpt : '$speaker said $excerpt';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      subtitle: Text(
        '[$index] ${_sourceLabel(hit.meeting)} · ${clock(hit.start)}',
      ),
      trailing: const Icon(Icons.play_arrow),
      onTap: () => Navigator.pop(context, hit),
    );
  }

  Widget _results(MeetingQuestionAnswer result) {
    final hasAnswer = result.citations.isNotEmpty;
    return ListView(
      children: [
        if (hasAnswer) ...[
          Text(
            _answerHeading(result.kind!),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          for (final (index, citation) in result.citations.indexed)
            _citation(citation, index + 1),
          if (result.citations.length > 1 &&
              result.kind != MeetingAnswerKind.attribution &&
              result.kind != MeetingAnswerKind.discussion)
            const Text(
              'These passages may reflect different points in the discussion. Check the sources for later changes.',
            ),
          const Divider(),
        ] else if (result.isQuestion)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              'There is not enough direct transcript evidence to answer this question.',
            ),
          ),
        if (result.related.isNotEmpty) ...[
          Text(
            'Related passages',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          for (final hit in result.related) _relatedPassage(hit),
        ] else if (!hasAnswer)
          const Text('No matching passages. Try a topic, phrase or name.'),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return AlertDialog(
      title: const Text('Ask your meeting library'),
      content: SizedBox(
        width: 620,
        height: 420,
        child: Column(
          children: [
            TextField(
              autofocus: true,
              controller: _query,
              decoration: const InputDecoration(
                labelText: 'Question or keywords',
              ),
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => unawaited(_search()),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _searching ? null : _search,
                child: const Text('Search'),
              ),
            ),
            Expanded(
              child: _searching
                  ? const Center(child: CircularProgressIndicator())
                  : _searchError
                  ? const Center(
                      child: Text('The search did not finish. Try again.'),
                    )
                  : result == null
                  ? const Center(
                      child: Text(
                        'Try “What did we decide about the inventory check?” or search for a phrase.',
                      ),
                    )
                  : _results(result),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

String _sourceLabel(Meeting meeting) =>
    '${meeting.title} · ${shortDate(meeting.started)}'
    '${meeting.id.contains('-conflict-') ? ' · Conflicting copy' : ''}';

MeetingQuestionAnswer _answerQuestion((List<Meeting>, String) request) =>
    answerMeetingQuestion(request.$1, request.$2);
