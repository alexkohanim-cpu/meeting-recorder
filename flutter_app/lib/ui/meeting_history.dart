import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/library.dart';
import '../engine/meeting_answers.dart';
import '../engine/meeting_history.dart';
import '../engine/meeting_notes.dart';
import 'follow_up_tile.dart';
import 'follow_ups.dart';
import 'you.dart';

/// The series a meeting belongs to, and what is still open from the earlier meetings in it.
Future<void> showMeetingHistory(
  BuildContext context, {
  required Meeting current,
  required List<Meeting> meetings,
  Map<String, MeetingSeries> series = const {}, // by folder, for the meetings already read
  required Future<void> Function() onChanged,
  required void Function(Meeting, double?) openMeeting,
}) async {
  final result = await showDialog<(Meeting?, double?)>(
    context: context,
    builder: (_) => _HistoryDialog(
      current: current,
      meetings: meetings,
      series: series,
      onChanged: onChanged,
    ),
  );
  if (result == null || !context.mounted) return;
  if (result.$1 case final meeting?) return openMeeting(meeting, result.$2);
  await showFollowUps(
    context,
    meetings: () => meetings,
    onChanged: onChanged,
    openMeeting: openMeeting,
    person: '', // "All follow-ups"
  );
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
    required this.series,
    required this.onChanged,
  });

  final Meeting current;
  final List<Meeting> meetings;
  final Map<String, MeetingSeries> series;
  final Future<void> Function() onChanged;

  @override
  State<_HistoryDialog> createState() => _HistoryDialogState();
}

class _HistoryDialogState extends State<_HistoryDialog> {
  static const _shown = 10;

  late final TextEditingController _series;
  late final List<String> _names = meetingSeriesNames(widget.meetings, known: widget.series);
  String _saved = '';
  String? _label;
  List<(Meeting, List<FollowUp>)> _earlier = const [];
  List<FollowUp> _carried = const [];
  RecapPreview? _preview;
  final _ticked = <(String, String)>{}; // stay on the list, so a wrong tick can be taken back
  bool _all = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _read();
    _series = TextEditingController(text: _saved);
  }

  @override
  void dispose() {
    _series.dispose();
    super.dispose();
  }

  /// Read what the dialog shows, once and after a change.
  void _read() {
    final history = readMeetingHistory(widget.current);
    _saved = history.series;
    _label = meetingSeriesLabel(widget.current);
    final previous = previousSeriesMeetings(widget.current, widget.meetings, known: widget.series);
    _earlier = [
      for (final (i, meeting) in previous.indexed)
        (meeting, _all || i < _shown ? readFollowUps(meeting) : const []),
    ];
    _preview = switch (previous.firstOrNull) {
      null => null,
      final latest => previewOf(
        latest,
        readMeetingNotes(latest),
        FollowUpPeople(latest),
        done: readMeetingHistory(latest).completed,
      ),
    };
    if (history.carryovers.isEmpty) {
      _carried = const [];
      return;
    }
    final series = {for (final meeting in previous) meeting.folder};
    // Only a meeting one of them names can have it, under its own folder or as a copy.
    bool named(Meeting meeting) => history.carryovers.any(
      (from) => from.folder == meeting.id || from.started.isAtSameMomentAs(meeting.started),
    );
    final all = [
      for (final meeting in widget.meetings)
        if (named(meeting)) ...readFollowUps(meeting),
    ];
    _carried = [
      for (final item in all)
        if (!series.contains(item.meeting.folder) && !item.suggested && history.includes(item, all)) item,
    ];
  }

  void _update(Meeting meeting, void Function() write) {
    String? error;
    try {
      write();
    } on StateError {
      error = meetingBusy(meeting) ?? 'This changed meanwhile. The list now shows how it is.';
    } on Exception {
      error = 'This could not be saved. Close this and try again.';
    }
    setState(() {
      _error = error;
      _read();
    });
    if (error == null) unawaited(widget.onChanged());
  }

  void _saveSeries() {
    if (_series.text.trim() == _saved) return;
    _update(widget.current, () => setMeetingSeries(widget.current, _series.text));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final earlier = _all ? _earlier : _earlier.take(_shown);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: const Text('Related meetings'),
      content: SizedBox(
        width: 620,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _seriesField(),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(error, style: TextStyle(color: theme.colorScheme.error)),
                  ),
                ),
              const SizedBox(height: 16),
              if (_label != null) ...[
                Text('Earlier meetings', style: theme.textTheme.titleMedium),
                if (_earlier.isEmpty) const Text('None yet. Give an earlier meeting the same series name.'),
              ],
              for (final (meeting, items) in earlier) ..._meeting(meeting, items),
              if (!_all && _earlier.length > _shown)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    onPressed: () => setState(() {
                      _all = true;
                      _read();
                    }),
                    child: Text('Show all ${_earlier.length} meetings'),
                  ),
                ),
              if (_carried.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('From other meetings', style: theme.textTheme.titleMedium),
                for (final item in _carried) _followUp(item, from: true),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, (null, null)),
          child: const Text('All follow-ups'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }

  Widget _seriesField() => ListenableBuilder(
    listenable: _series,
    builder: (_, _) {
      final typed = _series.text.trim();
      final changed = typed != _saved;
      final names = [
        if (changed || typed.isEmpty)
          for (final name in _names)
            if (name != typed && name.toLowerCase().contains(typed.toLowerCase())) name,
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _series,
            textInputAction: TextInputAction.done,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              labelText: 'Series',
              helperText: _saved.isEmpty && _label != null
                  ? 'From your calendar: $_label'
                  : 'Give meetings that repeat the same name.',
              helperMaxLines: 3,
              suffixIcon: changed ? TextButton(onPressed: _saveSeries, child: const Text('Save')) : null,
            ),
            onSubmitted: (_) => _saveSeries(),
          ),
          if (names.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final name in names.take(6))
                  ActionChip(
                    label: Text(name),
                    onPressed: () {
                      _series.text = name;
                      _saveSeries();
                    },
                  ),
              ],
            ),
          ],
        ],
      );
    },
  );

  List<Widget> _meeting(Meeting meeting, List<FollowUp> items) {
    final open = items.where(
      (item) => item.open || _ticked.contains((item.meeting.folder, item.line.id)),
    );
    // The main point of the latest one, unless it is a follow-up listed right below.
    final latest = meeting == _earlier.first.$1 && !open.any((item) => item.line.text == _preview?.text)
        ? _preview?.shown(You.instance.name)
        : null;
    return [
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(meetingLabel(meeting)),
        subtitle: latest == null && open.isNotEmpty
            ? null
            : Text([?latest, if (open.isEmpty) 'No open follow-ups'].join('\n')),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.pop(context, (meeting, null)),
      ),
      for (final item in open) _followUp(item),
    ];
  }

  Widget _followUp(FollowUp item, {bool from = false}) => FollowUpTile(
    key: ValueKey((item.meeting.folder, item.line.id)),
    item: item,
    today: DateTime.now(),
    you: You.instance.name,
    from: from ? meetingLabel(item.meeting) : null,
    onDone: (done) {
      _ticked.add((item.meeting.folder, item.line.id));
      _update(item.meeting, () => setActionDone(item.meeting, item.line.id, done));
    },
    onOpen: () => Navigator.pop(context, (item.meeting, item.line.hasSource ? item.line.start : null)),
  );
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
    MeetingAnswerKind.decision => 'What was decided',
    MeetingAnswerKind.decisionDate =>
      'Meetings where the decision was recorded',
    MeetingAnswerKind.deadline => 'When it is due',
    MeetingAnswerKind.followUp => 'Who said they would do what',
    MeetingAnswerKind.attribution => 'Who talked about it',
    MeetingAnswerKind.discussion => 'What was said',
  };

  Widget _relatedPassage(TranscriptReference hit) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(hit.quote, maxLines: 4, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${hit.speaker} · ${meetingLabel(hit.meeting)} · ${clock(hit.start)}',
      ),
      trailing: const Icon(Icons.play_arrow, semanticLabel: 'Open the meeting here'),
      onTap: () => Navigator.pop(context, hit),
    );
  }

  Widget _citation(MeetingAnswerCitation citation) {
    final hit = citation.reference;
    final speaker = citation.confirmedSpeaker;
    final excerpt = '“${citation.excerpt}”';
    final label = speaker == null ? excerpt : '$speaker said $excerpt';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      subtitle: Text(
        '${meetingLabel(hit.meeting)} · ${clock(hit.start)}',
      ),
      trailing: const Icon(Icons.play_arrow, semanticLabel: 'Open the meeting here'),
      onTap: () => Navigator.pop(context, hit),
    );
  }

  Widget _results(MeetingQuestionAnswer result) {
    final hasAnswer = result.citations.isNotEmpty;
    final cited = {for (final c in result.citations) (c.reference.meeting.id, c.reference.start)};
    final related = [
      for (final hit in result.related)
        if (!cited.contains((hit.meeting.id, hit.start))) hit,
    ];
    return ListView(
      children: [
        if (hasAnswer) ...[
          Text(
            _answerHeading(result.kind!),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          for (final citation in result.citations) _citation(citation),
          if (result.citations.length > 1 &&
              result.kind != MeetingAnswerKind.attribution &&
              result.kind != MeetingAnswerKind.discussion)
            const Text(
              'People may have changed their minds later. Open the newest one to check.',
            ),
        ] else if (result.isQuestion)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              'No clear answer in your transcripts.',
            ),
          ),
        if (related.isNotEmpty) ...[
          if (hasAnswer) const Divider(),
          Text(
            hasAnswer ? 'Also about this' : 'These parts may help',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          for (final hit in related) _relatedPassage(hit),
        ] else if (!hasAnswer)
          const Text('Nothing found. Try a name or another word.'),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: const Text('Ask meetings'),
      content: SizedBox(
        width: 620,
        height: 420,
        child: Column(
          children: [
            TextField(
              autofocus: true,
              controller: _query,
              decoration: const InputDecoration(
                labelText: 'Question or words',
                helperText: 'Answers come from your transcripts, on this device.',
                helperMaxLines: 2,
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
                        'For example: What did we decide about the inventory check?',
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

MeetingQuestionAnswer _answerQuestion((List<Meeting>, String) request) =>
    answerMeetingQuestion(request.$1, request.$2);
