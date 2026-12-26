// The list of meetings: headings by day, week and month, one calm row per meeting. Only the rows in
// sight are built, and a row is built again only when something about it changed.
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import '../engine/dates.dart';
import '../engine/job.dart';
import '../engine/library.dart' show clock;
import '../engine/library_index.dart';
import '../engine/library_search.dart';
import 'library_search.dart';
import 'voice_questions.dart' show checkingVoices;

class MeetingList extends StatefulWidget {
  const MeetingList({
    super.key,
    required this.entries,
    required this.search,
    required this.onOpen,
    this.onLongPress,
    this.selected,
    this.you,
    this.jobs = const {},
    this.recording,
    this.elapsed,
    this.header = const [],
    this.empty,
  });
  final List<LibraryEntry> entries;
  final LibrarySearch search;

  /// [hit]: what the search found in it, when the list shows results.
  final void Function(LibraryEntry entry, SearchHit? hit) onOpen;
  final void Function(LibraryEntry entry)? onLongPress;
  final String? selected; // meeting id
  final String? you; // the user's name: only what they have to do says "To do"
  final Map<String, Progress> jobs;
  final String? recording; // folder of the meeting being recorded
  final ValueListenable<int>? elapsed; // its length so far, in seconds
  final List<Widget> header; // scrolls away with the list; a search shows only what it found
  final Widget? empty; // shown under the header when there are no meetings

  @override
  State<MeetingList> createState() => _MeetingListState();
}

typedef _RowState = ({LibraryEntry entry, SearchHit? hit, bool selected, String? you, bool recording, Progress? job});

class _MeetingListState extends State<MeetingList> {
  List<LibraryEntry>? _entries;
  List<SearchHit>? _hits;
  DateTime _day = DateTime(0);
  List<String> _words = const [];
  final _items = <Object>[]; // a heading (String) or a meeting (SearchHit)
  final _rows = <String, (_RowState, Widget)>{};

  /// Headings and rows, worked out once per change of the library, the search or the day.
  void _arrange() {
    final now = DateTime.now(), today = DateTime(now.year, now.month, now.day), hits = widget.search.hits;
    if (identical(_entries, widget.entries) && identical(_hits, hits) && _day == today) return;
    _entries = widget.entries;
    _hits = hits;
    if (_day != today) _rows.clear(); // "Today, 2:00 PM" is not today's any more
    _day = today;
    _words = hits == null ? const [] : searchWords(widget.search.query);
    _items.clear();
    String? last;
    for (final hit in hits ?? [for (final e in widget.entries) SearchHit(e)]) {
      final group = groupOf(hit.entry.meeting.started, now);
      if (group != last) _items.add(last = group);
      _items.add(hit);
    }
  }

  Widget _row(SearchHit item) {
    final entry = item.entry, m = entry.meeting;
    final state = (
      entry: entry,
      hit: _hits == null ? null : item,
      selected: m.id == widget.selected,
      you: widget.you,
      recording: m.folder == widget.recording,
      job: widget.jobs[m.id],
    );
    final before = _rows[m.id];
    if (before != null && before.$1 == state) return before.$2; // the same widget: Flutter leaves the row alone
    final row = MeetingRow(
      key: ValueKey(m.id),
      entry: entry,
      hit: state.hit,
      words: _words,
      selected: state.selected,
      you: state.you,
      job: state.job,
      elapsed: state.recording ? widget.elapsed : null,
      onTap: () => widget.onOpen(entry, state.hit),
      onLongPress: () => widget.onLongPress?.call(entry),
    );
    _rows[m.id] = (state, row);
    return row;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.search,
        builder: (context, _) {
          _arrange();
          final header = _hits == null ? widget.header : const <Widget>[], top = header.length;
          final none = widget.entries.isEmpty && widget.empty != null;
          return ListView.builder(
            // Results start at the top; clearing the search goes back to where the list was.
            key: PageStorageKey(_hits == null ? '' : widget.search.query),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.only(bottom: 16),
            itemCount: top + (none ? 1 : _items.length),
            itemBuilder: (context, i) {
              if (i < top) return header[i];
              if (none) return widget.empty;
              final item = _items[i - top];
              return item is SearchHit ? _row(item) : _Heading(item as String);
            },
          );
        },
      );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 6),
        child: Semantics(
          header: true,
          child: Text(text,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary)),
        ),
      );
}

class MeetingRow extends StatelessWidget {
  const MeetingRow(
      {super.key,
      required this.entry,
      required this.selected,
      required this.onTap,
      this.onLongPress,
      this.you,
      this.job,
      this.hit,
      this.words = const [],
      this.elapsed});
  final LibraryEntry entry;
  final bool selected;
  final String? you;
  final Progress? job;
  final SearchHit? hit;
  final List<String> words; // looked for: shown in bold
  final ValueListenable<int>? elapsed; // the recording's length so far, while it records
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, m = entry.meeting;
    final strong = selected ? scheme.onSecondaryContainer : scheme.onSurface;
    final quiet = theme.textTheme.bodyMedium?.copyWith(color: selected ? scheme.onSecondaryContainer : scheme.onSurfaceVariant);
    final large = MediaQuery.textScalerOf(context).scale(10) > 13;
    final (status, color) = elapsed != null
        ? ('Recording', scheme.error)
        : job != null
            ? ('${job!.stage == checkingVoices ? 'Checking' : 'Transcribing'} ${(job!.fraction * 100).round()}%', scheme.tertiary)
            : m.working != null
                ? (m.working == 'speakers' ? 'Redoing speakers…' : 'Transcribing…', scheme.tertiary)
                : entry.ready
                    ? ('', scheme.primary) // the normal case needs no label
                    : ('No transcript yet', scheme.tertiary);
    Widget line(double? seconds, {bool running = false}) => Text(
          [
            if (entry.conflictCopy) 'Conflicting copy',
            whenInGroup(m.started),
            running ? clock(seconds) : lengthText(seconds),
            entry.people,
          ].where((s) => s.isNotEmpty).join(' · '),
          maxLines: large ? 3 : 1,
          overflow: TextOverflow.ellipsis,
          style: quiet,
        );
    final facts = elapsed == null
        ? line(m.seconds)
        : ValueListenableBuilder<int>(valueListenable: elapsed!, builder: (_, s, _) => line(s.toDouble(), running: true));
    final labels = [
      if (status.isNotEmpty) Text(status, style: theme.textTheme.labelMedium?.copyWith(color: selected ? strong : color)),
      if (entry.open.isNotEmpty) _OpenCount(entry.open.length),
    ];
    final said = hit?.text ?? (hit == null && status.isEmpty ? entry.preview?.shown(you) : null);
    final where = hit?.text == null
        ? ''
        : hit!.seconds == null
            ? 'Summary'
            : [clock(hit!.seconds), ?hit!.speaker].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: ListTile(
        selected: selected,
        selectedTileColor: scheme.secondaryContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        onTap: onTap,
        onLongPress: onLongPress,
        title: Text.rich(marked(m.title, words),
            maxLines: large ? 3 : 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(color: strong)),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SizedBox(height: 2),
          if (large) ...[
            facts,
            if (labels.isNotEmpty) Wrap(spacing: 8, runSpacing: 4, children: labels),
          ] else
            Row(children: [
              Expanded(child: facts),
              for (final label in labels) Padding(padding: const EdgeInsets.only(left: 8), child: label),
            ]),
          if (said != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text.rich(
                TextSpan(children: [
                  if (where.isNotEmpty) TextSpan(text: '$where\n', style: theme.textTheme.labelMedium?.copyWith(color: strong)),
                  marked(hit == null ? said : around(said, words), words),
                ]),
                maxLines: hit == null ? 1 : large ? 8 : 4,
                overflow: TextOverflow.ellipsis,
                style: quiet,
              ),
            ),
        ]),
      ),
    );
  }
}

/// "2 open": follow-ups someone kept and nobody has done yet.
class _OpenCount extends StatelessWidget {
  const _OpenCount(this.count);
  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    return Semantics(
      label: '$count open ${count == 1 ? 'follow-up' : 'follow-ups'}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: scheme.tertiaryContainer, borderRadius: BorderRadius.circular(10)),
        child: Text('$count open', style: theme.textTheme.labelMedium?.copyWith(color: scheme.onTertiaryContainer)),
      ),
    );
  }
}

/// [text] cut to what surrounds the first word looked for, so a long sentence still shows it.
String around(String text, List<String> words) {
  final lower = text.toLowerCase();
  if (text.length <= 140 || lower.length != text.length) return text;
  final at = [for (final w in words) lower.indexOf(w)].where((i) => i >= 0).fold(text.length, (a, b) => a < b ? a : b);
  if (at < 60 || at == text.length) return text;
  final space = text.indexOf(' ', at - 40);
  return '…${text.substring(space < 0 || space >= at ? at : space + 1)}';
}

/// [text] with the [words] looked for in bold.
TextSpan marked(String text, List<String> words) {
  final lower = text.toLowerCase();
  // A few letters change length in lower case; then the places would be wrong.
  if (words.isEmpty || lower.length != text.length) return TextSpan(text: text);
  final spans = <TextSpan>[];
  var from = 0;
  while (from < text.length) {
    int? at;
    var length = 0;
    for (final w in words) {
      final i = lower.indexOf(w, from);
      if (i < 0 || at != null && (i > at || i == at && w.length <= length)) continue;
      at = i;
      length = w.length;
    }
    if (at == null) break;
    if (at > from) spans.add(TextSpan(text: text.substring(from, at)));
    spans.add(TextSpan(text: text.substring(at, at + length), style: const TextStyle(fontWeight: FontWeight.bold)));
    from = at + length;
  }
  return TextSpan(children: [...spans, if (from < text.length) TextSpan(text: text.substring(from))]);
}
