import 'package:material_ui/material_ui.dart';

import '../engine/dates.dart';
import '../engine/library.dart' show clock;
import '../engine/meeting_notes.dart';

/// Calendar days from [today] to [day]; a clock change in between does not make one shorter.
int daysUntil(DateTime day, DateTime today) => DateTime.utc(day.year, day.month, day.day)
    .difference(DateTime.utc(today.year, today.month, today.day))
    .inDays;

String _day(DateTime day, DateTime today, {bool weekday = true}) {
  // "Jan 5" in December is clearly next month; half a year away it needs the year.
  final date = shortDate(day, year: daysUntil(day, today).abs() > 180);
  return weekday ? '${longDate(day).substring(0, 3)}, $date' : date;
}

/// "Today", "Tomorrow", "Fri, Jan 9", "Jan 5 · overdue".
String dueText(DateTime due, DateTime today) => switch (daysUntil(due, today)) {
  < 0 => '${_day(due, today, weekday: false)} · overdue',
  0 => 'Today',
  1 => 'Tomorrow',
  _ => _day(due, today),
};

/// One follow-up: a box to tick, what to do, who has it and when it is due.
class FollowUpTile extends StatelessWidget {
  const FollowUpTile({
    super.key,
    required this.line,
    required this.done,
    required this.today,
    this.from,
    this.onDone,
    this.onEdit,
    this.onRemove,
    this.onKeep,
    this.onOpen,
  });

  final MeetingNoteExcerpt line;
  final bool done;
  final DateTime today;

  /// "Budget review · Jan 5" when a list covers several meetings.
  final String? from;

  /// Null when the line cannot be changed now.
  final ValueChanged<bool>? onDone;
  final VoidCallback? onEdit, onRemove;

  /// Set for a line the app found that nobody has kept yet.
  final VoidCallback? onKeep;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final suggested = onKeep != null;
    final due = line.due;
    final overdue = due != null && !done && daysUntil(due, today) < 0;
    final facts = [
      if (line.owner != null) TextSpan(text: line.owner),
      if (due != null)
        TextSpan(
          text: overdue ? dueText(due, today) : 'Due ${_dueInLine(due)}',
          style: overdue ? TextStyle(color: colors.error, fontWeight: FontWeight.w600) : null,
        ),
      if (from != null) TextSpan(text: from),
      if (onOpen != null && line.hasSource)
        TextSpan(text: clock(line.start), style: TextStyle(color: colors.primary)),
    ];
    final text = Container(
      constraints: const BoxConstraints(minHeight: 44),
      alignment: AlignmentDirectional.centerStart,
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            line.text,
            style: theme.textTheme.bodyMedium!.copyWith(
              height: 1.4,
              color: done ? colors.onSurfaceVariant : null,
              decoration: done ? TextDecoration.lineThrough : null,
            ),
          ),
          if (facts.isNotEmpty)
            Text.rich(
              TextSpan(
                children: [
                  for (final (i, fact) in facts.indexed) ...[if (i > 0) const TextSpan(text: ' · '), fact],
                ],
              ),
              style: theme.textTheme.bodySmall!.copyWith(color: colors.onSurfaceVariant),
            ),
        ],
      ),
    );
    final keep = FilledButton.tonal(onPressed: onKeep, child: const Text('Keep'));
    final others = [
      if (onRemove != null) TextButton(onPressed: onRemove, child: const Text('Remove')),
      if (onEdit != null) IconButton(onPressed: onEdit, icon: const Icon(Icons.edit_outlined, size: 20), tooltip: 'Edit'),
    ];
    // The whole text opens the moment it was said: a bigger target than the time alone.
    final words = onOpen == null
        ? text
        : Semantics(
            button: true,
            child: Tooltip(
              message: from == null ? 'Listen from here' : 'Open the meeting',
              triggerMode: TooltipTriggerMode.manual, // a long press selects the words on a phone
              child: InkWell(borderRadius: BorderRadius.circular(8), onTap: onOpen, child: text),
            ),
          );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: LayoutBuilder(
        builder: (context, size) {
          final beside = size.maxWidth >= MediaQuery.textScalerOf(context).scale(480);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!suggested)
                SizedBox.square(
                  dimension: 44,
                  child: Checkbox(
                    value: done,
                    semanticLabel: line.text,
                    onChanged: onDone == null ? null : (value) => onDone!(value ?? false),
                  ),
                ),
              Expanded(
                child: suggested && !beside
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          words,
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: Wrap(
                              spacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [keep, ...others],
                            ),
                          ),
                        ],
                      )
                    : words,
              ),
              if (suggested && beside) Row(children: [const SizedBox(width: 8), keep, ...others]),
              if (!suggested && (onEdit != null || onRemove != null))
                PopupMenuButton<VoidCallback>(
                  tooltip: 'Edit or remove',
                  icon: const Icon(Icons.more_vert),
                  onSelected: (action) => action(),
                  itemBuilder: (_) => [
                    if (onEdit != null) PopupMenuItem(value: onEdit, child: const Text('Edit')),
                    if (onRemove != null) PopupMenuItem(value: onRemove, child: const Text('Remove')),
                  ],
                ),
            ],
          );
        },
      ),
    );
  }

  String _dueInLine(DateTime due) => switch (daysUntil(due, today)) {
    0 => 'today',
    1 => 'tomorrow',
    _ => _day(due, today),
  };
}

/// Asks what to do, who has it and by when. Null when cancelled. [below] adds a field of the caller's own.
Future<({String text, String? owner, DateTime? due})?> askFollowUp(
  BuildContext context, {
  String title = 'Edit follow-up',
  String text = '',
  String? owner,
  DateTime? due,
  List<String> people = const [],
  required DateTime today,
  Widget? below,
}) => showDialog(
  context: context,
  builder: (_) => _FollowUpDialog(title, text, owner, due, people, DateTime(today.year, today.month, today.day), below),
);

class _FollowUpDialog extends StatefulWidget {
  const _FollowUpDialog(this.title, this.text, this.owner, this.due, this.people, this.today, this.below);

  final String title, text;
  final String? owner;
  final DateTime? due;
  final List<String> people;
  final DateTime today;
  final Widget? below;

  @override
  State<_FollowUpDialog> createState() => _FollowUpDialogState();
}

class _FollowUpDialogState extends State<_FollowUpDialog> {
  late final _text = TextEditingController(text: widget.text);
  late final _owner = TextEditingController(text: widget.owner);
  late DateTime? _due = widget.due;

  @override
  void dispose() {
    _text.dispose();
    _owner.dispose();
    super.dispose();
  }

  DateTime _plus(int days) => DateTime(widget.today.year, widget.today.month, widget.today.day + days);

  void _save() {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    final owner = _owner.text.trim();
    Navigator.pop(context, (text: text, owner: owner.isEmpty ? null : owner, due: _due));
  }

  Future<void> _pick() async {
    final today = widget.today;
    final due = _due ?? today;
    final day = await showDatePicker(
      context: context,
      initialDate: due,
      firstDate: due.isBefore(today) ? due : today,
      lastDate: DateTime(today.year + 5, 12, 31),
      helpText: 'Due',
    );
    if (day != null && mounted) setState(() => _due = day);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final weekday = widget.today.weekday;
    final untilFriday = (DateTime.friday - weekday) % 7;
    final days = [
      ('Today', _plus(0)),
      ('Tomorrow', _plus(1)),
      // On Thursday and Friday the two before it already say so.
      if (untilFriday > 1) ('Friday', _plus(untilFriday)),
      ('Next week (${_day(_plus(8 - weekday), widget.today)})', _plus(8 - weekday)),
    ];
    // On a Sunday next week starts tomorrow: only the first chip for a day lights up.
    final chosen = days.where((day) => day.$2 == _due).firstOrNull;
    // With large text on a phone the tick takes the room of the date in "Next week (Mon, Dec 28)".
    final tick = MediaQuery.textScalerOf(context).scale(1) < 1.4;
    return AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: SizedBox(
        width: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _text,
              autofocus: true,
              minLines: 1,
              maxLines: 5,
              keyboardType: TextInputType.text,
              textInputAction: TextInputAction.done,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'What to do'),
              onSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _owner,
              textInputAction: TextInputAction.done,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Owner', hintText: 'Who does it?'),
              onSubmitted: (_) => _save(),
            ),
            if (widget.people.isNotEmpty) ...[
              const SizedBox(height: 8),
              ListenableBuilder(
                listenable: _owner,
                builder: (_, _) => Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final name in widget.people)
                      ChoiceChip(
                        label: Text(name),
                        selected: _owner.text.trim() == name,
                        onSelected: (on) => _owner.text = on ? name : '',
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            Text('Due', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final day in days)
                  ChoiceChip(
                    label: Text(day.$1, softWrap: true, maxLines: 4),
                    showCheckmark: tick,
                    tooltip: _day(day.$2, widget.today),
                    selected: day == chosen,
                    onSelected: (_) => setState(() => _due = day.$2),
                  ),
                ChoiceChip(
                  label: Text(_due == null || chosen != null ? 'Pick a day' : _day(_due!, widget.today)),
                  tooltip: 'Pick a day',
                  showCheckmark: tick,
                  selected: _due != null && chosen == null,
                  onSelected: (_) => _pick(),
                ),
                ChoiceChip(
                  label: const Text('No date'),
                  showCheckmark: tick,
                  selected: _due == null,
                  onSelected: (_) => setState(() => _due = null),
                ),
              ],
            ),
            if (widget.below case final below?) ...[const SizedBox(height: 16), below],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ListenableBuilder(
          listenable: _text,
          builder: (_, _) => FilledButton(
            onPressed: _text.text.trim().isEmpty ? null : _save,
            child: const Text('Save'),
          ),
        ),
      ],
    );
  }
}
