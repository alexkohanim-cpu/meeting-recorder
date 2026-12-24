import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/dates.dart';
import '../engine/library.dart';
import '../engine/meeting_history.dart';
import '../engine/meeting_notes.dart';
import 'follow_up_tile.dart';
import 'you.dart';

/// Every meeting's follow-ups in one place: what is open, whose it is, when it is due.
/// [openMeeting] opens a meeting, at a time in seconds when there is a source.
/// It opens on [person]: empty for everyone, null for the user's own once the app knows who that is.
/// [onPerson] hears what to open on next time.
Future<void> showFollowUps(
  BuildContext context, {
  required List<Meeting> Function() meetings,
  required Future<void> Function() onChanged,
  required void Function(Meeting meeting, double? seconds) openMeeting,
  String? person,
  void Function(String? person)? onPerson,
}) async {
  // Turning a tablet or resizing the window must not lose the filters and the place in the list.
  final page = GlobalKey();
  final opened = await showDialog<(Meeting, double?)>(
    context: context,
    useSafeArea: false,
    builder: (context) {
      final list = _FollowUpsPage(meetings, onChanged, person, onPerson, key: page);
      return MediaQuery.sizeOf(context).width < 700
          ? Dialog.fullscreen(child: list)
          : Dialog(
              clipBehavior: Clip.antiAlias,
              child: SizedBox(width: 760, height: 820, child: list),
            );
    },
  );
  if (opened != null && context.mounted) openMeeting(opened.$1, opened.$2);
}

/// What the button to this page says: how many can be for [you], and in [hint] how many others have.
/// [open]: who has each open follow-up. Without a [you] everything open counts.
({int number, String hint}) followUpsButton(List<FollowUpPerson?> open, String? you) {
  if (open.isEmpty) return (number: 0, hint: 'What to do from all meetings');
  if (you == null) return (number: open.length, hint: '${open.length} still open from all meetings');
  final (:yours, :unnamed, :others) = countFollowUps(open, you);
  final own = [if (yours > 0) '$yours for you', if (unnamed > 0) '$unnamed with no name yet'];
  return (
    number: yours + unnamed,
    hint: [
      own.isEmpty ? 'Nothing open for you.' : '${own.join(' and ')}.',
      if (others > 0) others == 1 ? 'Someone else has 1.' : 'Other people have $others.',
    ].join(' '),
  );
}

/// "Budget review · Jan 5": where a follow-up comes from.
String meetingLabel(Meeting meeting) =>
    '${meeting.title} · ${shortDate(meeting.started, year: meeting.started.year != DateTime.now().year)}'
    '${meeting.id.contains('-conflict-') ? ' · Conflicting copy' : ''}';

class _FollowUpsPage extends StatefulWidget {
  const _FollowUpsPage(this.meetings, this.onChanged, this.person, this.onPerson, {super.key});

  final List<Meeting> Function() meetings;
  final Future<void> Function() onChanged;
  final String? person;
  final void Function(String? person)? onPerson;

  @override
  State<_FollowUpsPage> createState() => _FollowUpsPageState();
}

class _FollowUpsPageState extends State<_FollowUpsPage> {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final _search = TextEditingController();
  final _items = <String, List<FollowUp>>{}; // meeting folder -> its lines
  bool _loading = true;

  // What the list shows, worked out when something changes instead of in every build.
  DateTime _today = DateTime.now();
  Map<FollowUpGroup, List<FollowUp>> _groups = const {};
  List<Object> _rows = const []; // a FollowUpGroup (its heading) or a FollowUp
  List<String> _people = const [];
  int _listed = 0; // before filtering
  ({List<String> names, bool clear}) _named = (names: const [], clear: false); // who the user can be

  /// Whose are shown; null for everyone's.
  late String? _person = switch (widget.person) { null => _you, '' => null, final name => name };
  String? get _you => You.instance.name;
  final _folded = <FollowUpGroup, bool>{};
  ({String text, String? owner, DateTime? due})? _unsaved;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Read every meeting, a few milliseconds at a time so the page opens and scrolls meanwhile.
  Future<void> _load() async {
    final meetings = widget.meetings();
    final slice = Stopwatch()..start();
    for (final meeting in meetings) {
      _items[meeting.folder] = readFollowUps(meeting);
      if (slice.elapsedMilliseconds < 8) continue;
      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
      slice.reset();
    }
    final folders = {for (final meeting in meetings) meeting.folder};
    _items.removeWhere((folder, _) => !folders.contains(folder));
    _named = namedPeople(meetings);
    _loading = false;
    _arrange();
  }

  void _arrange() => setState(() {
    _today = DateTime.now();
    final listed = [
      for (final items in _items.values)
        for (final item in items)
          if (followUpGroup(item, _today) != null) item,
    ];
    _listed = listed.length;
    final you = _you;
    _people = followUpOwners(listed.where((item) => !(item.who?.isSame(you) ?? false)));
    if (listed.isEmpty) _person = null;
    final chosen = _person;
    final first = switch (widget.person) { null || '' => null, final name => _same(name, you) ? null : name };
    // The one it opened with stands first: on a phone, a row to swipe must not hide whose list this is.
    // Someone chosen stays there when the last line of theirs is gone.
    _people = [
      if (first != null && listed.isNotEmpty) _people.where((name) => _same(name, first)).firstOrNull ?? first,
      ..._people.where((name) => !_same(name, first)),
      if (chosen != null && !_same(chosen, you) && !_same(chosen, first) && !_people.any((name) => _same(name, chosen)))
        chosen,
    ];
    _person = [?you, ..._people].where((name) => _same(name, chosen)).firstOrNull;
    _groups = groupFollowUps(listed, _today, owner: _person, unnamed: _person != null && _person == you, text: _search.text);
    _rows = [
      for (final MapEntry(key: group, value: items) in _groups.entries)
        if (items.isNotEmpty) ...[group, if (!_isFolded(group)) ...items],
    ];
  });

  static bool _same(String name, String? other) => other != null && nameKey(name) == nameKey(other);

  void _choose(String? person) {
    _person = person;
    final you = _you;
    widget.onPerson?.call(you == null ? person : _same(you, person) ? null : person ?? '');
    _arrange();
  }

  void _iAm(String name) {
    You.instance.set(name);
    _choose(name);
    _say('Your follow-ups now say “You”.', () {
      You.instance.set(null, ask: true);
      _choose(null);
    });
  }

  Future<void> _askName() async {
    final name = await askYourName(context, _named.names);
    if (name != null && name.isNotEmpty && mounted) _iAm(name);
  }

  void _neverAsk() {
    You.instance.set(null);
    _arrange();
    _say('You can still do this later. Open the menu beside Record and choose Your name.', () {
      You.instance.set(null, ask: true);
      _arrange();
    });
  }

  bool _isFolded(FollowUpGroup group) =>
      _search.text.trim().isEmpty &&
      (_folded[group] ??
          switch (group) {
            FollowUpGroup.done => true,
            FollowUpGroup.suggested => _groups[group]!.length > 5,
            _ => false,
          });

  List<FollowUp> get _open => [
    for (final MapEntry(key: group, value: items) in _groups.entries)
      if (group != FollowUpGroup.suggested && group != FollowUpGroup.done) ...items,
  ];

  void _say(String text, [VoidCallback? undo]) => _messenger.currentState!
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        persist: false,
        duration: const Duration(seconds: 7),
        action: undo == null ? null : SnackBarAction(label: 'Undo', onPressed: undo),
      ),
    );

  /// Save one change, show it, and offer to take it back. False when it could not be saved.
  bool _change(Meeting meeting, void Function() write, {String? said, void Function()? undo}) {
    try {
      write();
    } on StateError {
      _say(meetingBusy(meeting) ?? 'This line changed meanwhile. The list now shows how it is.');
      unawaited(_load());
      return false;
    } on Exception {
      _say('This could not be saved. Close the list and open it again.');
      unawaited(_load());
      return false;
    }
    _items[meeting.folder] = readFollowUps(meeting);
    _arrange();
    if (said != null) {
      _say(said, undo == null ? null : () => _change(meeting, undo));
    }
    unawaited(widget.onChanged());
    return true;
  }

  void _replace(FollowUp item, MeetingNoteExcerpt next, String said) => _change(
    item.meeting,
    () => replaceFollowUp(item.meeting, item.line, next),
    said: said,
    undo: () => replaceFollowUp(item.meeting, next, item.line),
  );

  void _tick(FollowUp item, bool done) => _change(
    item.meeting,
    () => setActionDone(item.meeting, item.line.id, done),
    said: done ? 'Done' : 'Back on the list',
    undo: () => setActionDone(item.meeting, item.line.id, !done),
  );

  List<String> _peopleOf(Meeting meeting) => distinctNames([?_you, ...meeting.names.values, ..._people]);

  Future<void> _edit(FollowUp item) async {
    if (meetingBusy(item.meeting) case final busy?) return _say(busy);
    final line = item.line;
    final answer = await askFollowUp(
      context,
      text: line.text,
      owner: item.who?.label,
      due: line.due,
      people: _peopleOf(item.meeting),
      today: _today,
    );
    if (answer == null || !mounted) return;
    _replace(
      item,
      FollowUpPeople(item.meeting).give(line, answer.owner).copyWith(
        editedText: answer.text == line.text ? null : answer.text,
        due: answer.due,
        approved: true,
      ),
      item.suggested ? 'Saved and kept' : 'Saved',
    );
  }

  Future<void> _add() async {
    final meetings = [
      for (final meeting in widget.meetings())
        if (meeting.working == null) meeting,
    ].take(30).toList();
    if (meetings.isEmpty) return _say('Record or import a meeting first.');
    var meeting = meetings.first;
    final answer = await askFollowUp(
      context,
      title: 'Add follow-up',
      text: _unsaved?.text ?? '',
      owner: _unsaved?.owner ?? _person,
      due: _unsaved?.due,
      people: _peopleOf(meeting),
      today: _today,
      below: DropdownButtonFormField<Meeting>(
        initialValue: meeting,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Meeting'),
        items: [
          for (final choice in meetings)
            DropdownMenuItem(
              value: choice,
              child: Text(meetingLabel(choice), overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (choice) => meeting = choice!,
      ),
    );
    if (answer == null || !mounted) return;
    _unsaved = answer; // offered again if this cannot be saved
    late MeetingNoteExcerpt added;
    final saved = _change(meeting, () {
      if (meetingBusy(meeting) case final busy?) throw StateError(busy);
      added = addMeetingNote(
        meeting,
        kind: MeetingNoteKind.action,
        text: answer.text,
        owner: answer.owner,
        due: answer.due,
      ).excerpts.lastWhere((line) => line.added && line.text == answer.text);
    });
    if (!saved) return;
    _unsaved = null;
    _say(
      'Added to ${meeting.title}',
      () => _change(meeting, () => replaceFollowUp(meeting, added, added.copyWith(removed: true))),
    );
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: followUpsText(_open, _today)));
    if (mounted) _say('List copied. Paste it in an e-mail.');
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 700;
    final copy = _open.isEmpty ? null : _copy;
    // Its own messenger: a message with Undo on the page below would be out of reach.
    return ScaffoldMessenger(
      key: _messenger,
      child: Scaffold(
        appBar: AppBar(
          leading: const CloseButton(),
          title: const Text('Follow-ups'),
          actions: [
            wide
                ? TextButton.icon(onPressed: copy, icon: const Icon(Icons.copy), label: const Text('Copy list'))
                : IconButton(onPressed: copy, icon: const Icon(Icons.copy), tooltip: 'Copy list'),
            const SizedBox(width: 8),
          ],
          bottom: !_loading
              ? null
              : const PreferredSize(
                  preferredSize: Size.fromHeight(4),
                  child: LinearProgressIndicator(semanticsLabel: 'Reading your meetings'),
                ),
        ),
        floatingActionButton: _loading
            ? null
            : FloatingActionButton.extended(
                onPressed: _add,
                icon: const Icon(Icons.add),
                label: const Text('Add follow-up'),
              ),
        body: _loading && _rows.isEmpty
            ? const SizedBox.shrink()
            : SafeArea(
                child: ListView.builder(
                  // Room to scroll the last line clear of the button.
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 96),
                  itemCount: _rows.length + 1,
                  itemBuilder: (context, index) => switch (index == 0 ? null : _rows[index - 1]) {
                    final FollowUpGroup group => _heading(group),
                    final FollowUp item => _tile(item),
                    _ => _top(wide),
                  },
                ),
              ),
      ),
    );
  }

  /// The filters, and what to say when nothing is open.
  Widget _top(bool wide) {
    final theme = Theme.of(context);
    final you = _you;
    final names = [
      for (final name in [?you, null, ..._people])
        ChoiceChip(
          label: Text(name == null ? 'Everyone' : name == you ? 'Yours' : name),
          selected: _person == name,
          onSelected: (_) => _choose(name),
        ),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (You.instance.ask && !_loading && _named.names.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: WhoIsYou(
                names: _named.names,
                clear: _named.clear,
                onName: _iAm,
                onOther: _askName,
                onNever: _neverAsk,
              ),
            ),
          if (_listed > 15 || _search.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: TextField(
                controller: _search,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: 'Find a follow-up',
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear',
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            _search.clear();
                            _arrange();
                          },
                        ),
                ),
                onChanged: (_) => _arrange(),
              ),
            ),
          if (names.length > 1 && _listed > 0)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              // One row to swipe on a phone; a mouse cannot swipe.
              child: wide
                  ? Wrap(spacing: 8, runSpacing: 8, children: names)
                  : SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(spacing: 8, children: names),
                    ),
            ),
          if (_open.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 12,
                children: [
                  Text(
                    _listed == 0
                        ? 'No follow-ups yet. Keep one on a meeting’s summary, or add one here.'
                        : _search.text.trim().isNotEmpty
                        ? 'Nothing open matches.'
                        : _person != null
                        ? _person == you
                              ? 'You have nothing open.'
                              : '$_person has nothing open.'
                        : 'Nothing is open right now.',
                    style: theme.textTheme.bodyLarge,
                  ),
                  if (_person != null)
                    FilledButton.tonal(onPressed: () => _choose(null), child: const Text('Show everyone')),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _heading(FollowUpGroup group) {
    final theme = Theme.of(context);
    // A search shows everything it finds, so there is nothing to fold then.
    final folds =
        _search.text.trim().isEmpty && (group == FollowUpGroup.suggested || group == FollowUpGroup.done);
    final folded = _isFolded(group);
    final title = Text(
      '${group.label} (${_groups[group]!.length})',
      style: theme.textTheme.titleMedium!.copyWith(
        color: group == FollowUpGroup.overdue ? theme.colorScheme.error : null,
      ),
    );
    if (!folds) {
      return Semantics(
        header: true,
        child: Padding(padding: const EdgeInsets.fromLTRB(12, 16, 12, 0), child: title),
      );
    }
    return Semantics(
      header: true,
      expanded: !folded,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        title: title,
        subtitle: group == FollowUpGroup.suggested
            ? const Text('Found in your meetings. Keep the ones you want to track.')
            : null,
        trailing: Icon(folded ? Icons.expand_more : Icons.expand_less),
        onTap: () {
          _folded[group] = !folded;
          _arrange();
        },
      ),
    );
  }

  Widget _tile(FollowUp item) {
    final line = item.line;
    return FollowUpTile(
      key: ValueKey((item.meeting.folder, line.id)),
      item: item,
      today: _today,
      you: _you,
      from: meetingLabel(item.meeting),
      onDone: item.suggested ? null : (done) => _tick(item, done),
      onKeep: item.suggested ? () => _replace(item, line.copyWith(approved: true), 'Kept') : null,
      onEdit: () => _edit(item),
      onRemove: () => _replace(item, line.copyWith(removed: true), 'Removed'),
      onOpen: () => Navigator.pop(context, (item.meeting, line.hasSource ? line.start : null)),
    );
  }
}
