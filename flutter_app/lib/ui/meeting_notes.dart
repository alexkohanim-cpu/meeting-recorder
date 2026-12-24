// A meeting's summary: what to do next, what was decided, what is still open, and where it was said.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../engine/bookmarks.dart';
import '../engine/library.dart';
import '../engine/meeting_history.dart';
import '../engine/meeting_notes.dart';
import '../engine/ollama_recap.dart' show modelLabel;
import 'follow_up_tile.dart';
import 'paths.dart' show onMobile;
import 'summary_model.dart';
import 'summary_settings.dart';
import 'summary_upkeep.dart' show quickSummary;
import 'you.dart';

class MeetingSummary extends StatefulWidget {
  const MeetingSummary({
    super.key,
    required this.meeting,
    required this.onChanged,
    required this.onOpenSource,
    required this.canEdit,
    this.onNameVoice,
  });

  final Meeting meeting;
  final VoidCallback onChanged;

  /// Open the transcript at a time and play from there.
  final ValueChanged<double> onOpenSource;
  final bool canEdit;

  /// Ask who a voice is.
  final ValueChanged<int>? onNameVoice;

  @override
  State<MeetingSummary> createState() => _MeetingSummaryState();
}

const _saveAgain = Duration(seconds: 10);

typedef _Person = ({int spk, String name, bool sure, double seconds, double share});

class _MeetingSummaryState extends State<MeetingSummary> {
  MeetingNotes? notes;
  Set<String> done = const {};
  late FollowUpPeople owners;
  final followUps = <MeetingNoteExcerpt, FollowUp>{}; // who has each line, looked up once
  List<MeetingBookmark> marks = const [];
  List<_Person> people = const [];
  bool stale = false;
  bool writing = false; // the quick summary is being put together
  String? tried; // the transcript the quick summary was already tried on
  bool modelWasWriting = false;
  int older = 0; // other meetings without a real summary, asked about once
  bool modelsHere = false; // this computer has a language model, but none is chosen yet
  LocalModel? better; // the one to offer
  List<LocalModel> installed = const [];
  bool allSuggested = false; // every suggested follow-up is shown, not just the first few
  String? problem;

  final mine = TextEditingController();
  final mineFocus = FocusNode();
  Timer? saveMine;

  /// My notes that could not be saved yet, by meeting folder: tried again here and when it is opened again.
  static final unsaved = <String, String>{};
  bool leaving = false;

  Meeting get meeting => widget.meeting;
  SummaryModel get models => SummaryModel.instance;
  SummaryRun? get run => models.run?.folder == meeting.folder ? models.run : null;

  @override
  void initState() {
    super.initState();
    load();
    mineFocus.addListener(() {
      if (!mineFocus.hasFocus) keepMine();
    });
    models.addListener(onModel);
    You.instance.addListener(onYou);
    modelWasWriting = run != null;
    ensureSummary();
    if (!onMobile && models.offer) {
      models.installed().then((found) {
        if (!mounted || found.isEmpty) return;
        setState(() {
          installed = found;
          modelsHere = true;
          better = found.where((model) => model.suggested).firstOrNull;
        });
      });
    }
  }

  @override
  void didUpdateWidget(MeetingSummary old) {
    super.didUpdateWidget(old);
    if (!identical(old.meeting, meeting)) {
      if (old.meeting.folder != meeting.folder) {
        keepMine(old.meeting);
        problem = null;
        tried = null;
        allSuggested = false;
      }
      load();
    }
    ensureSummary();
  }

  @override
  void dispose() {
    models.removeListener(onModel);
    You.instance.removeListener(onYou);
    soon?.cancel();
    leaving = true;
    keepMine();
    saveMine?.cancel();
    mine.dispose();
    mineFocus.dispose();
    super.dispose();
  }

  /// Everything on this page, read from the meeting's folder once per change and never while building.
  void load() {
    notes = readMeetingNotes(meeting)?.named(meeting);
    done = readMeetingHistory(meeting).completed;
    owners = FollowUpPeople(meeting);
    followUps.clear();
    try {
      marks = readMeetingBookmarks(meeting.folder);
    } on FormatException {
      marks = const [];
    }
    stale = notes?.isStale(meeting) ?? false;
    final talk = meeting.talk;
    final spoken = talk.values.fold(0.0, (sum, s) => sum + s);
    people = [
      for (final spk in meeting.speakerOrder)
        if (!meeting.isBrief(spk, talk))
          (
            spk: spk,
            name: meeting.nameOf(spk),
            sure:
                (meeting.names['$spk'] ?? '').isNotEmpty &&
                (!meeting.guessed.containsKey('$spk') || meeting.automatic.contains('$spk')),
            seconds: talk[spk] ?? 0,
            share: spoken > 0 ? (talk[spk] ?? 0) / spoken : 0,
          ),
    ]..sort((a, b) => b.seconds.compareTo(a.seconds));
    // Words being typed are newer than the file, which has no new line at its end: setting the text for
    // that alone would take away the line just started, and the cursor's place.
    if (saveMine == null) {
      final kept = unsaved[meeting.folder];
      final saved = (kept ?? notes?.personalNotes ?? '').trim();
      if (mine.text.trim() != saved) mine.text = saved;
      if (kept != null) saveMine = Timer(_saveAgain, keepMine);
    }
  }

  /// The model finished or stopped, here or for a summary started from another screen.
  void onModel() {
    final now = run != null;
    if (modelWasWriting && !now) load();
    modelWasWriting = now;
    if (mounted) setState(() {});
  }

  void onYou() => setState(() {}); // theirs say "You" and come first

  FollowUp followUp(MeetingNoteExcerpt line) =>
      followUps[line] ??= FollowUp(meeting, line, done: done.contains(line.id), people: owners);

  /// Write the quick summary without being asked when there is none, when the transcript changed since,
  /// or when an older version of the app wrote it. One written by a model is only replaced on request.
  /// Then the model writes the real one, for someone who has that turned on.
  void ensureSummary() {
    if (writing || run != null || !widget.canEdit) return;
    if (!needsQuickSummary(meeting, notes)) return ensureAccount();
    final transcript = meetingNotesSourceDigest(meeting);
    if (tried == transcript) return;
    tried = transcript;
    writeQuick();
  }

  /// Transcripts whose summary was started here by itself: once each, so that Stop means stop.
  static final started = <String>{};
  String get thisOne => '${meeting.folder} ${meetingNotesSourceDigest(meeting)}';
  Timer? soon;

  /// Someone who only looks something up in the transcript is gone before the model has started.
  void ensureAccount() {
    bool needed() => models.automatic && models.run == null && notes != null && (notes!.model == null || stale);
    if (!needed() || meeting.turns.isEmpty || (soon?.isActive ?? false)) return;
    final folder = meeting.folder;
    soon = Timer(const Duration(seconds: 2), () {
      if (!mounted || meeting.folder != folder || !widget.canEdit || models.recording() || !needed()) return;
      if (!started.contains(thisOne)) writeWithModel(asked: false);
    });
  }

  Future<void> writeQuick([MeetingNotesTemplate? template]) async {
    if (writing) return;
    final about = meeting, changed = widget.onChanged;
    final job = (about, template ?? notes?.template ?? MeetingNotesTemplate.general, notes);
    // A short transcript takes a few milliseconds: no need to hand it to another thread.
    final long = about.turns.length > 150;
    writing = true;
    problem = null;
    try {
      final written = long ? await compute(quickSummary, job) : quickSummary(job);
      if (workingOn(about.folder) != null) return;
      putMeetingNotes(about, written, automatic: template == null);
    } on FormatException {
      problem = 'The summary of this meeting cannot be read here. If a newer version of the app wrote it, update this one.';
    } catch (_) {
      problem = 'The summary could not be saved. Check that this computer has free space, then try again.';
    } finally {
      writing = false;
    }
    if (mounted) {
      setState(load);
      WidgetsBinding.instance.addPostFrameCallback((_) => changed());
    } else {
      changed();
    }
  }

  /// Without [asked] nobody waits for it: when names or words change meanwhile, it is written again after
  /// the meeting is closed.
  Future<void> writeWithModel({bool asked = true}) async {
    final changed = widget.onChanged, about = meeting.folder;
    started.add(thisOne);
    setState(() => problem = null);
    final went = await models.write(meeting);
    changed();
    if (!mounted || meeting.folder != about) return;
    setState(() {
      problem = !asked && went == SummaryModel.changedMeanwhile ? null : went;
      load();
    });
  }

  /// Save what is typed under My notes. Called a moment after typing stops and when leaving.
  void keepMine([Meeting? about]) {
    if (saveMine == null) return;
    saveMine!.cancel();
    saveMine = null;
    final text = mine.text.trim(), to = about ?? meeting;
    final tried = unsaved.remove(to.folder) != null;
    if (text == (notes?.personalNotes ?? '')) return;
    final changed = widget.onChanged;
    try {
      final saved = editMeetingNotes(
        to,
        (current) => (current ?? generateMeetingNotes(to)).copyWith(personalNotes: text),
      );
      if (about == null) notes = saved?.named(meeting);
      WidgetsBinding.instance.addPostFrameCallback((_) => changed());
    } catch (error) {
      unsaved[to.folder] = text;
      if (leaving) return;
      if (about == null) saveMine = Timer(_saveAgain, keepMine);
      if (tried) return; // said once
      say(
        error is FormatException
            ? 'Your notes cannot be saved, because the summary of this meeting cannot be read here. Copy them to keep them.'
            : 'Your notes could not be saved yet. Leave the app open: it tries again while you are on this meeting.',
      );
    }
  }

  void say(String text, {VoidCallback? undo}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          persist: false,
          action: undo == null ? null : SnackBarAction(label: 'Undo', onPressed: undo),
        ),
      );
  }

  /// Make one saved change, show it, and offer to take it back.
  bool change(void Function() write, {String? said, void Function()? back}) {
    if (!widget.canEdit || workingOn(meeting.folder) != null) {
      say('Wait for the transcript to finish. Then try again.');
      return false;
    }
    try {
      write();
    } on StateError {
      if (mounted) setState(load);
      say('This line changed in the meantime. Here is the newest version.');
      return false;
    } catch (_) {
      say('That could not be saved. Try again.');
      return false;
    }
    if (mounted) setState(load);
    widget.onChanged();
    if (said != null) say(said, undo: back == null ? null : () => change(back));
    return true;
  }

  void put(String id, MeetingNoteExcerpt Function(MeetingNoteExcerpt) edit) =>
      updateMeetingNote(meeting, id, edit);

  void remove(MeetingNoteExcerpt line) => change(
    () => put(line.id, (l) => l.copyWith(removed: true)),
    said: 'Removed',
    back: () => put(line.id, (l) => l.copyWith(removed: false)),
  );

  void keep(MeetingNoteExcerpt line) => change(
    () => put(line.id, (l) => l.copyWith(approved: true)),
    said: 'Kept',
    back: () => put(line.id, (l) => l.copyWith(approved: false)),
  );

  void keepAll(List<MeetingNoteExcerpt> lines) {
    final ids = {for (final line in lines) line.id};
    void mark(bool approved) => editMeetingNotes(
      meeting,
      (current) => current?.copyWith(
        excerpts: [
          for (final l in current.excerpts) ids.contains(l.id) ? l.copyWith(approved: approved) : l,
        ],
      ),
    );
    change(() => mark(true), said: 'Kept ${lines.length} follow-ups', back: () => mark(false));
  }

  void tick(MeetingNoteExcerpt line, bool value) => change(
    () => setActionDone(meeting, line.id, value),
    said: value ? 'Done' : 'Open again',
    back: () => setActionDone(meeting, line.id, !value),
  );

  List<String> get names => distinctNames([
    ?You.instance.name,
    for (final person in people)
      if (person.sure) person.name,
    for (final line in notes?.ofKind(MeetingNoteKind.action) ?? const <MeetingNoteExcerpt>[])
      if (followUp(line).who case final who? when who.voice == null) who.name,
  ]);

  Future<void> editFollowUp([MeetingNoteExcerpt? line]) async {
    final given = await askFollowUp(
      context,
      title: line == null ? 'Add follow-up' : 'Edit follow-up',
      text: line?.text ?? '',
      owner: line == null ? null : followUp(line).who?.label,
      due: line?.due,
      people: names,
      today: DateTime.now(),
    );
    if (given == null) return; // saved also when this page went away under the dialog (a turned phone)
    final suggested = line != null && !line.approved;
    change(
      line == null
          ? () => addMeetingNote(
              meeting,
              kind: MeetingNoteKind.action,
              text: given.text,
              owner: given.owner,
              due: given.due,
            )
          : () => put(
              line.id,
              (l) => owners.give(l, given.owner).copyWith(
                editedText: given.text == l.text ? null : given.text,
                due: given.due,
                approved: true,
              ),
            ),
      // The line moves up to the kept ones: say so.
      said: suggested ? 'Saved and kept' : null,
      back: suggested ? () => put(line.id, (_) => line) : null,
    );
  }

  Future<void> editLine(MeetingNoteKind kind, [MeetingNoteExcerpt? line]) async {
    final text = await showDialog<String>(
      context: context,
      builder: (_) => _LineDialog(
        title: line == null ? 'Add to ${(notes?.heading(kind) ?? kind.label).toLowerCase()}' : 'Edit',
        text: line?.text ?? '',
        said: line != null && line.hasSource && line.text != line.sourceText ? line.sourceText : null,
      ),
    );
    if (text == null || text == line?.text) return;
    change(
      line == null
          ? () => addMeetingNote(meeting, kind: kind, text: text)
          : () => put(line.id, (l) => l.copyWith(editedText: text)),
    );
  }

  String get asText => exportMeetingNotes(meeting, notes!, done: done, marks: marks);

  Future<void> copy({bool everything = false}) async {
    keepMine();
    await Clipboard.setData(
      ClipboardData(text: exportMeetingNotes(meeting, notes!, done: done, marks: marks, everything: everything)),
    );
    final own = notes!.personalNotes.trim().isNotEmpty || marks.any((mark) => mark.note.isNotEmpty);
    say('Summary copied${own ? ', with your notes at the end' : ''}. Paste it into an e-mail or a document.');
  }

  Future<void> share(BuildContext button) async {
    keepMine();
    final box = button.findRenderObject() as RenderBox?;
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: asText,
          subject: meeting.title,
          sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (_) {
      say('Sharing did not open. Use Copy summary instead.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = notes;
    return LayoutBuilder(
      builder: (context, size) {
        final wide = size.maxWidth >= 860;
        // Rows bring 8 px of their own for the highlight: together they line up with the meeting's title.
        final margin = size.maxWidth < 480 ? 8.0 : 16.0;
        final now = current == null ? const <Widget>[] : outcome(context, current);
        final about = [
          if (current != null && current.topics.isNotEmpty) ...topics(current),
          if (current != null) ...points(current),
          if (people.isNotEmpty) ...talk(context),
          ...myNotes(context),
        ];
        Widget rows(List<Widget> children, {double top = 0, double bottom = 0}) => SliverPadding(
          padding: EdgeInsets.fromLTRB(margin, top, margin, bottom),
          sliver: SliverList.list(children: children),
        );
        return SelectionArea(
          child: _ScreenFirst(
            all: wide,
            slivers: [
              rows(top: 8, [
                Padding(padding: _inset, child: bar(context, current)),
                if (problem != null)
                  Padding(
                    padding: _inset.copyWith(top: 12),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(problem!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ),
                  ),
                if (current == null)
                  problem != null ? const SizedBox.shrink() : Padding(
                    padding: _inset.copyWith(top: 16),
                    child: Text(
                      meeting.damaged
                          ? 'The transcript of this meeting is damaged, so there is nothing to summarize.'
                          : meeting.turns.isEmpty
                          ? 'No speech was found in this recording, so there is nothing to summarize.'
                          : writing
                          ? 'Writing the summary…'
                          : 'There is no summary yet.',
                    ),
                  )
                else if (stale && current.model != null && run == null)
                  notice(context)
                else if (canOffer case final model? when models.offer && run == null && widget.canEdit)
                  offer(context, model)
                else if (older > 0)
                  offerOlder(context),
              ]),
              if (wide)
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: margin),
                  sliver: SliverCrossAxisGroup(
                    slivers: [
                      SliverCrossAxisExpanded(flex: 3, sliver: SliverList.list(children: now)),
                      const SliverConstrainedCrossAxis(maxExtent: 28, sliver: SliverToBoxAdapter()),
                      SliverCrossAxisExpanded(flex: 2, sliver: SliverList.list(children: about)),
                    ],
                  ),
                )
              else
                rows([...now, ...about]),
              rows(bottom: 36, [
                if (current != null) Padding(padding: _inset.copyWith(top: 24), child: credit(context, current)),
              ]),
            ],
          ),
        );
      },
    );
  }

  Widget bar(BuildContext context, MeetingNotes? current) {
    final writer = models.writer();
    final going = run;
    final free = widget.canEdit && !writing && meeting.turns.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (current != null)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.copy, size: 18),
                      label: const Text('Copy summary'),
                      onPressed: copy,
                    ),
                  if (current != null && onMobile)
                    Builder(
                      builder: (button) => OutlinedButton.icon(
                        icon: const Icon(Icons.ios_share, size: 18),
                        label: const Text('Share'),
                        onPressed: () => share(button),
                      ),
                    ),
                  if (current == null && !writing && free)
                    FilledButton(onPressed: writeQuick, child: const Text('Write the summary')),
                  if (writer != null && going == null && (current?.model == null || stale))
                    Tooltip(
                      message: models.run == null
                          ? 'Takes a few minutes. The model runs on this computer.'
                          : 'Another summary is being written. Try again when it is done.',
                      child: FilledButton.tonalIcon(
                        icon: const Icon(Icons.auto_awesome, size: 18),
                        label: Text('Write with ${writer.label}'),
                        onPressed: free && models.run == null ? writeWithModel : null,
                      ),
                    ),
                ],
              ),
            ),
            PopupMenuButton<VoidCallback>(
              tooltip: 'Summary options',
              icon: const Icon(Icons.tune), // the meeting's own ⋮ menu is right above it
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                if (current != null)
                  PopupMenuItem(value: () => copy(everything: true), child: const Text('Copy every list')),
                PopupMenuItem(
                  enabled: free && going == null,
                  value: writeAgain,
                  child: const Text('Write it again'),
                ),
                if (current?.model != null)
                  PopupMenuItem(
                    enabled: free && going == null,
                    value: writeQuick,
                    child: const Text('Use the quick summary'),
                  ),
                const PopupMenuDivider(),
                const PopupMenuItem(enabled: false, height: 32, child: Text('Kind of meeting')),
                for (final option in MeetingNotesTemplate.values)
                  CheckedPopupMenuItem(
                    enabled: free && going == null,
                    checked: option == (current?.template ?? MeetingNotesTemplate.general),
                    value: () => writeQuick(option),
                    child: Text(option.label),
                  ),
                if (!onMobile) ...[
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: () => showSummarySettings(context),
                    child: const Text('Summary settings'),
                  ),
                ],
              ],
            ),
          ],
        ),
        if (going != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${going.writer.label} is writing the summary. You can keep working.'),
                    Semantics(liveRegion: true, child: _Quiet('${going.doing}…')),
                  ],
                ),
              ),
              TextButton(
                onPressed: () {
                  started.add(thisOne);
                  models.stop();
                },
                child: const Text('Stop'),
              ),
            ],
          ),
          LinearProgressIndicator(value: going.total > 0 ? (going.step / going.total).clamp(0, 1) : null),
        ],
      ],
    );
  }

  /// Said until someone answers: most people would never look for this in a menu.
  Widget offer(BuildContext context, LocalModel model) => _card(
    context,
    'This computer can write a real summary of every meeting: who met, what was decided, who does what '
    'and what is still open. ${model.label} writes it here in a few minutes. Nothing is sent anywhere.',
    [
      TextButton(onPressed: models.declineOffer, child: const Text('No thanks')),
      TextButton(
        onPressed: () {
          models.choose(model.name, automatic: true);
          final here = notes?.model == null;
          final others = models.olderCount() - (here ? 1 : 0);
          if (others > 0) setState(() => older = others);
          if (here) writeWithModel();
        },
        child: const Text('Turn on'),
      ),
    ],
  );

  /// Right after it was turned on.
  Widget offerOlder(BuildContext context) => _card(
    context,
    older == 1
        ? 'One more meeting of the last two months has only a list of sentences. Write its summary too?'
        : '$older more meetings of the last two months have only a list of sentences. Write their summaries too? '
              'It goes on in the background while the app is open.',
    [
      TextButton(onPressed: () => setState(() => older = 0), child: const Text('Only new ones')),
      TextButton(
        onPressed: () {
          models.writeOlder();
          setState(() => older = 0);
        },
        child: Text(older == 1 ? 'Write it' : 'Write them'),
      ),
    ],
  );

  Widget _card(BuildContext context, String text, List<Widget> buttons) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: _inset.copyWith(top: 12),
      child: Material(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Text(text, style: TextStyle(color: scheme.onSecondaryContainer)),
              ),
              Wrap(alignment: WrapAlignment.end, children: buttons),
            ],
          ),
        ),
      ),
    );
  }

  /// The model to offer: the one already chosen, else the best one here.
  LocalModel? get canOffer => meeting.turns.isEmpty
      ? null
      : models.chosen == null
      ? better
      : installed.where((model) => model.name == models.chosen).firstOrNull;

  void writeAgain() => notes?.model != null && models.writer() != null ? writeWithModel() : writeQuick();

  Widget notice(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: _inset.copyWith(top: 12),
      child: Material(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  models.automatic
                      ? 'Names or words changed after this was written. A new one is written when you leave this meeting.'
                      : 'Names or words changed after this was written.',
                  style: TextStyle(color: scheme.onSecondaryContainer),
                ),
              ),
              TextButton(onPressed: widget.canEdit ? writeAgain : null, child: Text(models.automatic ? 'Write it now' : 'Write again')),
            ],
          ),
        ),
      ),
    );
  }

  /// What came of the meeting: the overview, what to do, what was decided and what is open.
  List<Widget> outcome(BuildContext context, MeetingNotes current) {
    final theme = Theme.of(context);
    final you = You.instance.name;
    final (kept, suggested) = sortFollowUps(current, done, yours: (line) => followUp(line).who?.isSame(you) ?? false);
    final open = kept.where((line) => !done.contains(line.id)).length;
    final today = DateTime.now();
    final edit = widget.canEdit;
    // A long list of guesses must not push the decisions off the screen. One more is not worth a button.
    final few = allSuggested || suggested.length <= 4 ? suggested : suggested.sublist(0, 3);
    FollowUpTile tile(MeetingNoteExcerpt line, {required bool isKept}) => FollowUpTile(
      key: ValueKey(line.id),
      item: followUp(line),
      today: today,
      you: you,
      onNameVoice: edit ? widget.onNameVoice : null,
      onDone: edit && isKept ? (value) => tick(line, value) : null,
      onKeep: edit && !isKept ? () => keep(line) : null,
      onEdit: edit ? () => editFollowUp(line) : null,
      onRemove: edit ? () => remove(line) : null,
      onOpen: line.hasSource ? () => widget.onOpenSource(line.start) : null,
    );
    return [
      for (final paragraph in _paragraphs(current))
        Padding(
          padding: _inset.copyWith(top: 12),
          child: Text(paragraph, style: theme.textTheme.bodyLarge?.copyWith(height: 1.5)),
        ),
      ..._section(
        MeetingNoteKind.action.label,
        note: open > 0 ? '$open open' : null,
        onAdd: edit ? editFollowUp : null,
        children: [
          if (kept.isEmpty && suggested.isEmpty)
            const Padding(padding: _inset, child: _Quiet('Nothing found. Add one if something is missing.')),
          for (final line in kept) tile(line, isKept: true),
          if (suggested.isNotEmpty) ...[
            Padding(
              padding: _inset.copyWith(top: kept.isEmpty ? 0 : 12),
              child: Row(
                children: [
                  const Expanded(child: _Quiet('Suggested. Keep the ones that matter.')),
                  if (suggested.length > 1 && edit)
                    TextButton(onPressed: () => keepAll(suggested), child: const Text('Keep all')),
                ],
              ),
            ),
            for (final line in few) tile(line, isKept: false),
            if (few.length < suggested.length)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: () => setState(() => allSuggested = true),
                  child: Text('Show ${suggested.length - few.length} more'),
                ),
              ),
          ],
        ],
      ),
      ..._section(
        MeetingNoteKind.decision.label,
        onAdd: edit ? () => editLine(MeetingNoteKind.decision) : null,
        children: [
          if (current.ofKind(MeetingNoteKind.decision).isEmpty) const Padding(padding: _inset, child: _Quiet('None found.')),
          for (final line in current.ofKind(MeetingNoteKind.decision)) row(line),
        ],
      ),
      for (final kind in MeetingNoteKind.values)
        if (kind != MeetingNoteKind.action &&
            kind != MeetingNoteKind.decision &&
            kind != MeetingNoteKind.overview &&
            current.ofKind(kind).isNotEmpty)
          ..._section(current.heading(kind), children: [for (final line in current.ofKind(kind)) row(line)]),
    ];
  }

  /// What happened, in sentences: from the model, else what the app can say by itself.
  List<String> _paragraphs(MeetingNotes current) {
    final account = current.overview?.trim() ?? '';
    final text = account.isEmpty ? openingText(meeting, current) : account;
    return [for (final part in text.split(RegExp(r'\n\s*\n'))) if (part.trim().isNotEmpty) part.trim()];
  }

  List<Widget> points(MeetingNotes current) => [
    if (current.ofKind(MeetingNoteKind.overview).isNotEmpty)
      ..._section(
        MeetingNoteKind.overview.label,
        children: [for (final line in current.ofKind(MeetingNoteKind.overview)) row(line)],
      ),
  ];

  Widget row(MeetingNoteExcerpt line) => _Line(
    key: ValueKey(line.id),
    line: line,
    onOpen: line.hasSource ? () => widget.onOpenSource(line.start) : null,
    onEdit: widget.canEdit ? () => editLine(line.kind, line) : null,
    onRemove: widget.canEdit ? () => remove(line) : null,
    onFollowUp: widget.canEdit
        ? () => change(
            () => put(line.id, (l) => l.copyWith(kind: MeetingNoteKind.action, approved: true)),
            said: 'Moved to follow-ups',
            back: () => put(line.id, (l) => l.copyWith(kind: line.kind, approved: line.approved)),
          )
        : null,
  );

  List<Widget> topics(MeetingNotes current) => _section(
    'Topics',
    children: [
      for (final topic in current.topics)
        _Jump(
          seconds: topic.start,
          hours: current.topics.last.start >= 3600,
          title: topic.title,
          detail: topic.summary,
          onOpen: () => widget.onOpenSource(topic.start),
        ),
    ],
  );

  List<Widget> talk(BuildContext context) {
    final theme = Theme.of(context);
    return _section(
      'People',
      children: [
        for (final person in people.take(12))
          Padding(
            padding: _inset.copyWith(top: 4, bottom: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: person.sure || widget.onNameVoice == null || !widget.canEdit
                            ? Text(person.name)
                            : TextButton(
                                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
                                onPressed: () => widget.onNameVoice!(person.spk),
                                child: Text(
                                  meeting.guessed.containsKey('${person.spk}')
                                      ? 'Is this ${person.name}?'
                                      : 'Name ${person.name.toLowerCase()}',
                                ),
                              ),
                      ),
                    ),
                    Text(
                      '${_talkTime(person.seconds)} · ${(person.share * 100).round()}%',
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                ExcludeSemantics(
                  child: LinearProgressIndicator(
                    value: person.share.clamp(0, 1),
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  List<Widget> myNotes(BuildContext context) => _section(
    'My notes',
    children: [
      Padding(
        padding: _inset,
        child: Semantics(
          label: 'My notes',
          // While typing, Ctrl+R must not start a recording and take this page away.
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.keyR, control: true): () {},
              const SingleActivator(LogicalKeyboardKey.keyR, meta: true): () {},
            },
            child: TextField(
              controller: mine,
              focusNode: mineFocus,
              enabled: widget.canEdit || mineFocus.hasFocus,
              minLines: 2,
              maxLines: null,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                hintText: 'Type your own notes. They save as you type.',
                border: OutlineInputBorder(),
              ),
              onChanged: (_) {
                saveMine?.cancel();
                saveMine = Timer(const Duration(milliseconds: 900), keepMine);
              },
            ),
          ),
        ),
      ),
      if (marks.isNotEmpty) const SizedBox(height: 8),
      for (final mark in marks)
        _Jump(
          seconds: mark.seconds,
          hours: marks.last.seconds >= 3600,
          title: mark.note.isEmpty ? 'Marked moment' : mark.note,
          onOpen: () => widget.onOpenSource(mark.seconds),
        ),
    ],
  );

  Widget credit(BuildContext context, MeetingNotes current) => Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 8,
    children: [
      _Quiet(
        current.model == null
            ? 'Quick summary, made on this device. Tap a line to check the exact words.'
            : 'Written by ${modelLabel(current.model!)} on your computer. Tap a line to check the exact words.',
      ),
      if (modelsHere && models.writer() == null)
        TextButton(onPressed: () => showSummarySettings(context), child: const Text('Get better summaries'))
      else if (current.model != null && models.chosen == current.model && !models.automatic)
        TextButton(
          onPressed: () {
            models.choose(models.chosen, automatic: true);
            say(
              'From now on every new transcript gets one.',
              undo: () => models.choose(models.chosen, automatic: false),
            );
          },
          child: const Text('Do this after every meeting'),
        ),
    ],
  );
}

const _inset = EdgeInsets.symmetric(horizontal: 8);

String _talkTime(double seconds) => seconds < 90 ? '${seconds.round()} s' : '${(seconds / 60).round()} min';

class _Quiet extends StatelessWidget {
  const _Quiet(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(text, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant));
  }
}

/// A title and what is under it, as rows of the page's list.
List<Widget> _section(String title, {String? note, VoidCallback? onAdd, required List<Widget> children}) => [
  _Title(title, note: note, onAdd: onAdd),
  // Each read out by itself, under its own title.
  for (final child in children)
    Semantics(key: child.key == null ? null : ValueKey((title, child.key)), container: true, child: child),
];

/// Builds what is on the screen, and the rows below it over the next frames: a whole summary at once
/// takes longer than a frame. With [all] every row ends up there, so Select all takes the whole page.
class _ScreenFirst extends StatefulWidget {
  const _ScreenFirst({required this.all, required this.slivers});
  final bool all;
  final List<Widget> slivers;

  @override
  State<_ScreenFirst> createState() => _ScreenFirstState();
}

class _ScreenFirstState extends State<_ScreenFirst> {
  double below = 0;

  @override
  void initState() {
    super.initState();
    more();
  }

  void more() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || below >= (widget.all ? 9000 : 250)) return;
    setState(() => below = below * 1.5 + 250);
    more();
  });

  @override
  void didUpdateWidget(_ScreenFirst old) {
    super.didUpdateWidget(old);
    if (widget.all && !old.all) more(); // the window became wider
  }

  @override
  Widget build(BuildContext context) => CustomScrollView(
    scrollCacheExtent: ScrollCacheExtent.pixels(below),
    slivers: widget.slivers,
  );
}

class _Title extends StatelessWidget {
  const _Title(this.title, {this.note, this.onAdd});
  final String title;
  final String? note;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 40),
      margin: const EdgeInsets.only(top: 16),
      padding: _inset,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              container: true,
              child: Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                  if (note != null) _Quiet(note!),
                ],
              ),
            ),
          ),
          if (onAdd != null)
            TextButton.icon(
              icon: const Icon(Icons.add, size: 18),
              label: Text('Add', semanticsLabel: 'Add to ${title.toLowerCase()}'),
              onPressed: onAdd,
            ),
        ],
      ),
    );
  }
}

/// A statement from the meeting. Tapping it plays the moment it was said.
class _Line extends StatelessWidget {
  const _Line({super.key, required this.line, this.onOpen, this.onEdit, this.onRemove, this.onFollowUp});
  final MeetingNoteExcerpt line;
  final VoidCallback? onOpen, onEdit, onRemove, onFollowUp;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: _Tap(
            onTap: onOpen,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(line.text, style: theme.textTheme.bodyMedium?.copyWith(height: 1.4)),
                if (onOpen != null || line.speaker != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: _Quiet([if (onOpen != null) clock(line.start), ?line.speaker].join(' · ')),
                  ),
              ],
            ),
          ),
        ),
        if (onEdit != null || onRemove != null)
          PopupMenuButton<VoidCallback>(
            tooltip: 'Edit or remove',
            icon: const Icon(Icons.more_vert),
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              if (onEdit != null) PopupMenuItem(value: onEdit, child: const Text('Edit')),
              if (onFollowUp != null) PopupMenuItem(value: onFollowUp, child: const Text('Make it a follow-up')),
              if (onRemove != null) PopupMenuItem(value: onRemove, child: const Text('Remove')),
            ],
          ),
      ],
    );
  }
}

/// A moment in the recording: its time, what it is, and a tap to go there.
class _Jump extends StatelessWidget {
  const _Jump({required this.seconds, required this.hours, required this.title, this.detail, required this.onOpen});
  final double seconds;

  /// The list has times over an hour: leave room, so all titles start at the same place.
  final bool hours;
  final String title;
  final String? detail;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _Tap(
      onTap: onOpen,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(minWidth: MediaQuery.textScalerOf(context).scale(hours ? 46 : 32)),
            child: Text(
              clock(seconds),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.primary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.bodyMedium),
                if (detail != null && detail!.isNotEmpty) _Quiet(detail!),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A row that can be tapped anywhere, tall enough for a thumb.
class _Tap extends StatelessWidget {
  const _Tap({required this.onTap, required this.child});
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final row = Container(
      constraints: const BoxConstraints(minHeight: 44),
      alignment: AlignmentDirectional.centerStart,
      padding: _inset.copyWith(top: 6, bottom: 6),
      child: child,
    );
    if (onTap == null) return row;
    return Semantics(
      button: true,
      child: Tooltip(
        message: 'Listen from here',
        waitDuration: const Duration(milliseconds: 600),
        triggerMode: TooltipTriggerMode.manual, // a long press selects the words on a phone
        child: InkWell(borderRadius: BorderRadius.circular(8), onTap: onTap, child: row),
      ),
    );
  }
}

class _LineDialog extends StatefulWidget {
  const _LineDialog({required this.title, required this.text, this.said});
  final String title, text;

  /// The exact words, when the line was shortened.
  final String? said;

  @override
  State<_LineDialog> createState() => _LineDialogState();
}

class _LineDialogState extends State<_LineDialog> {
  late final text = TextEditingController(text: widget.text);

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  void save() {
    if (text.text.trim().isNotEmpty) Navigator.pop(context, text.text.trim());
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.title),
    content: SizedBox(
      width: 480,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: text,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Text'),
            minLines: 1,
            maxLines: 6,
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.done,
            textCapitalization: TextCapitalization.sentences,
            onSubmitted: (_) => save(),
          ),
          if (widget.said != null) ...[
            const SizedBox(height: 16),
            _Quiet('Said in the meeting: “${widget.said!.replaceAll('\n', ' … ')}”'),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: save, child: const Text('Save')),
    ],
  );
}
