import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:path/path.dart' as pth;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../engine/dates.dart';
import '../engine/due_days.dart';
import '../engine/job.dart';
import '../engine/library.dart';
import '../engine/meeting_notes.dart';
import '../engine/naming.dart' show correctWords, render;
import '../engine/plain_error.dart';
import '../engine/voice_check.dart' show takeBackVoiceAnswer;
import '../record/player.dart';
import 'bookmarks.dart';
import 'calendar_match.dart';
import 'edit.dart';
import 'meeting_attachments.dart';
import 'meeting_notes.dart';
import 'messages_above.dart';
import 'paths.dart' show onMobile;
import 'transcript_search.dart';
import 'voice_questions.dart';


/// Speaker names are written in these colors: every one reads at 4.5:1 or better on its background.
const speakerColors = [
  Color(0xFF1F5FA6), Color(0xFF00695C), Color(0xFF9A4112), Color(0xFF7B4BB0),
  Color(0xFF2E6B30), Color(0xFFAD2E5A), Color(0xFF52606E), Color(0xFF755B00),
];
const speakerColorsDark = [
  Color(0xFF9CC4F5), Color(0xFF6FD3C4), Color(0xFFF5B08A), Color(0xFFCFB1F2),
  Color(0xFF94D197), Color(0xFFF7A3BF), Color(0xFFB5C2CF), Color(0xFFDDC46C),
];

/// The color of the [index]th voice of a meeting, in the light or dark theme in use.
Color speakerColor(BuildContext context, int index) =>
    (Theme.of(context).brightness == Brightness.dark ? speakerColorsDark : speakerColors)[index % speakerColors.length];

enum _MeetingPage { summary, transcript, files }
enum _MeetingAction { rename, copyTranscript, shareTranscript, shareRecording, redoSpeakers, checkVoices, undoCheck, addRecording, related, openFolder, delete }
enum _PassageAction { name, copy, copyQuote, followUp, decision, myNotes, someoneElse, partSomeoneElse, correct }

/// A button's name, with the key that does the same on a computer.
String _withKey(String label, String key) => onMobile ? label : '$label ($key)';

/// Lines of text stay short enough to read on a wide screen.
const _readingWidth = 760.0;

const _busy = beingWorkedOn;

/// Where someone is in the open meeting. The window keeps it while the meeting moves between its place
/// beside the list and a page of its own.
class MeetingPlace {
  _MeetingPage _page = _MeetingPage.summary;
  int _top = 0; // the first passage in sight, and how far down it is
  double _topAt = 0;
  bool _follow = true;
}

class MeetingView extends StatefulWidget {
  const MeetingView({
    super.key,
    required this.meeting,
    required this.player,
    required this.onTranscribe,
    required this.onChanged,
    required this.onDeleted,
    required this.onLearn,
    required this.onRespeak,
    this.onCheckVoices,
    this.onUndoCheck,
    this.isFree,
    required this.onAddSecond,
    required this.missingModels,
    required this.modelsFolder,
    this.getModels,
    this.onOpenSeries,
    this.onClose,
    this.onBack,
    this.place,
    this.people,
    this.sourcePassage,
    this.find,
    this.findSerial = 0,
    this.libraryBusy = false,
    this.job,
    this.error,
  });
  final Meeting meeting;
  final Player player;
  final Progress? job;
  final String? error;
  final List<String> missingModels;
  final String modelsFolder;
  final Widget? getModels; // while models are missing: the button that downloads them, then its progress
  final VoidCallback? onOpenSeries, onClose;

  /// Set when the meeting is a page of its own (phones): its first line then also has the way back.
  final VoidCallback? onBack;
  final MeetingPlace? place;

  /// Who is in all the meetings (peopleIn). Asked when a naming dialog opens.
  final List<String> Function()? people;
  final bool libraryBusy;
  final VoidCallback onTranscribe, onChanged, onDeleted, onLearn, onRespeak, onAddSecond;

  /// Listen again to who said what, and take back what that changed.
  final VoidCallback? onCheckVoices, onUndoCheck;

  /// Whether nothing works on this meeting. For an Undo that is still offered when another meeting is on the screen.
  final bool Function()? isFree;
  final ({double seconds, int serial})? sourcePassage;

  /// What the library search was looking for when this meeting was opened from its results.
  final String? find;
  final int findSerial; // another number: opened from the results again, perhaps for the same words

  /// Ctrl+F for the whole window: look in the transcript that is open. False when there is none to look in.
  static bool findInOpenTranscript() => _MeetingViewState._current?.findInTranscript() ?? false;

  @override
  State<MeetingView> createState() => _MeetingViewState();
}

class _MeetingViewState extends State<MeetingView> {
  final items = ItemScrollController();
  final positions = ItemPositionsListener.create();
  static _MeetingViewState? _current;

  /// Gets the player's keys (Space, Left, Right) while no field or button has the focus.
  final keys = FocusNode(debugLabel: 'meeting', skipTraversal: true);
  late final search = TranscriptSearch(onShow: _showMatch);
  final _matchText = GlobalKey(); // the words of the passage with the current match
  bool _atMatch = false; // looking at a match: playback must not scroll away from it
  List<List<Map<String, dynamic>>> words = const []; // empty until read: the text is on screen first
  List<int> offsets = const []; // index of each passage's first word in the meeting's word list
  List<String> _texts = const [];
  Future<void> _reading = Future.value();
  bool _elsewhere = false; // another app is working on this meeting
  bool _lineAway = false; // nothing about who said what above the passages
  bool picking = false; // choosing the words someone else said
  int? anchor; // the first of them
  bool _allVoices = false;
  bool editingTitle = false;
  bool _titleWaits = false; // a new title, entered while the app works on the meeting
  late final title = TextEditingController(text: widget.meeting.title);
  late final place = widget.place ?? MeetingPlace();
  bool get follow => place._follow;
  set follow(bool on) => place._follow = on;
  _MeetingPage get page => place._page;
  set page(_MeetingPage next) => place._page = next;
  int lastFollowed = -1;
  (int, double)? _held; // what is being read, and how far down it has to stay when the list is laid out again
  ScrollPosition? _scroll; // of the list, once it was scrolled

  Meeting get m => widget.meeting;
  Player get player => widget.player;

  @override
  void initState() {
    super.initState();
    _current = this;
    if (m.damaged) page = _MeetingPage.transcript; // which says so, and can write it again
    _elsewhere = workingOn(m.folder) != null;
    _lineAway = voiceLineAway(m.folder);
    _words();
    player.load(m.playable);
    player.addListener(_onPlayer);
    positions.itemPositions.addListener(_keepPlace);
    if (player.path != null && player.path == m.playable) _onPlayer(); // it plays on from where it was
    _openSourcePassage();
    _findFromLibrary();
    _takeKeys();
  }

  @override
  void didUpdateWidget(MeetingView old) {
    super.didUpdateWidget(old);
    // Progress, or the line about who said what, comes or goes above the passages.
    final heading = (old.job == null) != (widget.job == null) ||
        old.meeting.voiceCheck?.questions.length != m.voiceCheck?.questions.length;
    if (heading || !identical(old.meeting, m)) _hold(old.meeting, heading: heading);
    if (!identical(old.meeting, m)) {
      _lineAway = voiceLineAway(m.folder);
      final followed = lastFollowed == spot.value.passage;
      _words();
      if (spot.value.passage >= 0) spot.value = spotAt(player.position);
      if (followed) lastFollowed = spot.value.passage; // it has another number now: no reason to scroll to it
      if (old.meeting.playable != m.playable && !player.playing) player.load(m.playable);
    }
    _elsewhere = workingOn(m.folder) != null;
    if (!editingTitle) title.text = m.title;
    if (_titleWaits && canEditMeeting) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _titleWaits) commitTitle();
      });
    }
    if (old.sourcePassage != widget.sourcePassage) _openSourcePassage();
    if (old.find != widget.find || old.findSerial != widget.findSerial) _findFromLibrary();
  }

  @override
  void dispose() {
    if (identical(_current, this)) _current = null;
    player.removeListener(_onPlayer);
    title.dispose();
    spot.dispose();
    search.dispose();
    keys.dispose();
    super.dispose();
  }

  int get _header => 1;

  /// Looks at the disk, for the moment something is changed. What is drawn uses [_canEdit].
  bool get canEditMeeting => mounted && !widget.libraryBusy && widget.job == null && m.working == null && workingOn(m.folder) == null;

  bool get _canEdit => !widget.libraryBusy && widget.job == null && m.working == null && !_elsewhere;

  void _openSourcePassage() {
    final request = widget.sourcePassage;
    if (request == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || widget.sourcePassage != request) return;
      await player.load(m.playable);
      if (!mounted || widget.sourcePassage != request) return;
      openTranscriptFrom(request.seconds);
    });
  }

  void _words() {
    final meeting = m;
    final texts = [for (final t in m.turns) t['text'] as String];
    // The same text keeps the words it has until the new ones are read (a name changed, say).
    if (!listEquals(texts, _texts)) {
      words = const [];
      offsets = const [];
    }
    _texts = texts;
    search.passages = texts;
    if (texts.fold(0, (n, text) => n + text.length) < 20000) {
      _useWords(m.passageWords());
      return;
    }
    final drawn = WidgetsBinding.instance.endOfFrame; // the text first, then the words behind it
    _reading = drawn.then((_) => meeting.loadPassageWords()).then((read) {
      if (!mounted || !identical(meeting, m)) return;
      setState(() => _useWords(read));
      if (spot.value.passage >= 0) spot.value = spotAt(player.position);
    });
  }

  void _useWords(List<List<Map<String, dynamic>>> read) {
    words = read;
    offsets = [];
    var n = 0;
    for (final w in words) {
      offsets.add(n);
      n += w.length;
    }
  }

  List get allWords => [for (final w in words) ...w];

  /// A transcript from before the time of every word was kept. No single passage of it can be given to someone else.
  bool get _untimed => words.isNotEmpty && words.every((w) => w.isEmpty);

  /// Ask who [spk] is and save the name. [passage]: the one it was asked from. Perhaps only that one is wrong.
  Future<void> nameSpeaker(int spk, {Map<String, dynamic>? passage}) async {
    if (!mounted) return;
    if (!canEditMeeting) return toast(_busy);
    final meeting = m, was = m.names['$spk'] ?? '', messenger = ScaffoldMessenger.of(context);
    final go = passage == null || m.playable == null; // asked from a passage, that one stays in sight while others are heard
    final name = await askSpeakerName(context, m, spk, often: widget.people?.call() ?? const [], play: (i, start) {
      if (go && items.isAttached) items.scrollTo(index: i + _header, duration: const Duration(milliseconds: 300), alignment: 0.15);
      playFrom(start, follow: go);
    }, onOnlyThis: passage == null || _untimed ? null : () => _act(passage, _PassageAction.someoneElse));
    _takeKeys();
    if (name == null || name == was && !meeting.guessed.containsKey('$spk')) return;
    _saveWho(messenger, () => renameSpeaker(meeting.folder, spk, name, seen: meeting), name.isEmpty
        ? 'Name removed'
        : name == was
        ? '$name confirmed'
        : was.isEmpty
        ? '${meeting.nameOf(spk)} is now $name'
        : 'Name changed to $name');
  }

  /// Ask who said the words [first] to [last] and save it. [passage]: they are all of this one.
  Future<void> giveWords(int first, int last, String what, {Map<String, dynamic>? passage}) async {
    final all = allWords, meeting = m, messenger = ScaffoldMessenger.of(context);
    if (all.isEmpty) return;
    final said = all.sublist(first, last + 1), named = passage != null && nameIsSure(m, (passage['spk'] as num).toInt());
    final pick = await pickSpeaker(context, m, all, first, last, what,
        often: widget.people?.call() ?? const [], onRename: named ? () => _act(passage, _PassageAction.name) : null);
    _takeKeys();
    if (pick == null) return;
    final name = pick.$2 ?? meeting.names['${pick.$1}'] ?? '';
    bool theirs(num spk) => nameIsSure(meeting, spk.toInt()) && meeting.nameOf(spk.toInt()).toLowerCase() == name.toLowerCase();
    if (said.every((w) => theirs(w['spk']))) return;
    _saveWho(messenger, () => moveWords(meeting.folder, first, last, spk: pick.$1, name: pick.$2, seen: meeting, said: said),
        name.isEmpty ? 'Speaker changed' : 'Changed to $name');
  }

  /// Save who said something and offer Undo. The voice library learns after both: that also takes back a voice it was
  /// taught by mistake. [messenger] is still there when this view is not (the phone was turned under the dialog).
  void _saveWho(ScaffoldMessengerState messenger, String? Function() save, String done) {
    final folder = m.folder, changed = widget.onChanged, learn = widget.onLearn;
    final isFree = widget.isFree;
    bool free() => mounted ? canEditMeeting : (isFree?.call() ?? workingOn(folder) == null);
    void say(String text) => messenger.showSnackBar(shortMessage(messenger.context, text));
    messenger.clearSnackBars();
    if (!free()) return say(_busy);
    final (error, undo) = undoable(folder, save);
    if (undo == null) {
      changed(); // perhaps what is on the screen is no longer true
      return say(error!);
    }
    void offer(String text) => messenger.showSnackBar(_undoBar(messenger.context, text, () {
      if (!free()) return offer(_busy);
      if (undo() case final error?) return say(error);
      messenger.clearSnackBars(); // the voice it learned may be waiting to be told
      changed();
      learn();
    }));
    changed();
    learn();
    offer(done);
  }

  /// "Someone else said part of this": the first word they said, then the last.
  void pickWord(int index) {
    final a = anchor;
    if (a == null) return setState(() => anchor = index);
    stopPicking();
    final first = a < index ? a : index, last = a < index ? index : a;
    giveWords(first, last, first == last ? 'this word' : 'these words');
  }

  void stopPicking() => setState(() {
    picking = false;
    anchor = null;
  });

  /// Take the player's keys unless a field, a button or something on top of this page is using the keyboard.
  void _takeKeys() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted || !_onTop) return;
        final now = FocusManager.instance.primaryFocus;
        if (now == null || keys.ancestors.contains(now)) keys.requestFocus();
      })
      ..scheduleFrame();
  }

  bool get _onTop => ModalRoute.of(context)?.isCurrent ?? true;

  KeyEventResult _playerKeys(FocusNode node, KeyEvent event) {
    final pressed = HardwareKeyboard.instance;
    if (!keys.hasPrimaryFocus || m.playable == null || event is KeyUpEvent ||
        pressed.isControlPressed || pressed.isMetaPressed || pressed.isAltPressed) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.space:
        if (event is KeyDownEvent) togglePlay();
      case LogicalKeyboardKey.arrowLeft:
        skip(-10);
      case LogicalKeyboardKey.arrowRight:
        skip(10);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  double get _length => player.length > 0 ? player.length : (m.seconds ?? 0);
  void togglePlay() => player.playing ? player.toggle() : playFrom(player.position);
  void skip(double seconds) => player.seek((player.position + seconds).clamp(0, _length).toDouble());

  void show(_MeetingPage next) {
    if (next == page) return;
    lastFollowed = -1; // still playing: the transcript opens at the part being heard
    _scroll = null;
    setState(() => page = next);
  }

  /// The transcript was [old] until now. New names can take more or fewer lines above the passages, so can what else
  /// stands there ([heading]), and a passage given to the voice before it joins that one: what is being read stays
  /// where it is.
  void _hold(Meeting old, {required bool heading}) {
    int count(Map<String, dynamic> turn) => ' '.allMatches(turn['text'] as String).length + 1;
    List<(int, String)> passages(Meeting of) { // the number of its first word, and who says it
      var word = 0;
      final out = <(int, String)>[];
      for (final t in of.turns) {
        out.add((word, shownName(of, (t['spk'] as num).toInt())));
        word += count(t);
      }
      return out;
    }

    int holding(int word, List<(int, String)> passages) => passages.lastIndexWhere((p) => p.$1 <= word);
    if (!items.isAttached) { // on another page meanwhile
      final i = place._top - _header, before = i < 0 ? const <(int, String)>[] : passages(old);
      if (i >= 0 && i < before.length) place._top = holding(before[i].$1, passages(m)) + _header;
      return;
    }
    if (_scroll?.isScrollingNotifier.value ?? false) return; // a jump would take the list from under the finger
    final seen = [...positions.itemPositions.value]..sort((a, b) => a.index - b.index);
    if (seen.isEmpty || seen.first.index < _header && seen.first.itemLeadingEdge >= 0) return; // at the top
    final before = passages(old), now = passages(m);
    if (now.isEmpty || !heading && listEquals(before, now)) return;
    (int, double)? about; // when everything in sight has another beginning now
    for (final (index, edge, end) in [
      for (final p in seen) (p.index, p.itemLeadingEdge, p.itemTrailingEdge),
      (seen.last.index + 1, seen.last.itemTrailingEdge, double.infinity), // not in sight, but it starts where the last one ends
    ]) {
      final i = index - _header;
      if (i < 0 || i >= before.length) continue;
      final word = (end - edge) / count(old.turns[i]); // how high one is
      final at = holding(before[i].$1 + (edge < 0 ? -edge ~/ word : 0), now); // what the first one in sight is in now
      if (now[at].$1 == before[i].$1) {
        _held = (at + _header, edge);
        return;
      }
      about ??= (at + _header, edge + (now[at].$1 - before[i].$1) * word);
    }
    _held = about;
  }

  void _keepPlace() {
    final held = _held;
    _held = null;
    if (held != null && items.isAttached &&
        !positions.itemPositions.value.any((p) => p.index == held.$1 && (p.itemLeadingEdge - held.$2).abs() < .002)) {
      return items.jumpTo(index: held.$1, alignment: held.$2);
    }
    final top = positions.itemPositions.value.where((p) => p.itemTrailingEdge > 0);
    if (top.isEmpty) return;
    final first = top.reduce((a, b) => a.index < b.index ? a : b);
    place._top = first.index;
    place._topAt = first.itemLeadingEdge;
  }

  /// Open the search over the transcript, from whichever page is shown.
  bool findInTranscript() {
    if (!mounted || !_onTop || m.turns.isEmpty) return false;
    show(_MeetingPage.transcript);
    setState(() => search.start(from: _readingFrom()));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) search.focus.requestFocus();
    });
    return true;
  }

  /// Opened from the library's search: start at the first place those words were said. A meeting
  /// found by its title or summary opens as usual.
  void _findFromLibrary() {
    final find = widget.find?.trim() ?? '';
    if (find.isEmpty || findPhrase(_texts, find).isEmpty) return;
    page = _MeetingPage.transcript;
    search
      ..close() // the same words again go back to the first place
      ..start(text: find);
  }

  void closeSearch() {
    setState(search.close);
    _atMatch = false;
    keys.requestFocus();
  }

  int _readingFrom() {
    final seen = positions.itemPositions.value.where((p) => p.itemTrailingEdge > 0).map((p) => p.index);
    return seen.isEmpty ? 0 : (seen.reduce((a, b) => a < b ? a : b) - _header).clamp(0, m.turns.length);
  }

  void _showMatch(TranscriptMatch match) {
    follow = false;
    _atMatch = true;
    if (items.isAttached) return _scrollToMatch(match);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToMatch(match));
  }

  void _scrollToMatch(TranscriptMatch match) {
    if (!mounted || !items.isAttached || search.match != match) return;
    final index = match.passage + _header;
    final seen = positions.itemPositions.value.any((p) => p.index == index && p.itemLeadingEdge >= 0 && p.itemTrailingEdge <= 1);
    if (!seen) items.jumpTo(index: index, alignment: 0.2);
    // One person can talk for longer than the screen is tall: bring the words themselves into view.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        final shown = _matchText.currentContext, text = shown?.findRenderObject();
        if (search.match != match || shown == null || text is! RenderParagraph) return;
        final boxes = text.getBoxesForSelection(TextSelection(baseOffset: match.start, extentOffset: match.end));
        final scroll = Scrollable.of(shown), screen = scroll.context.findRenderObject() as RenderBox;
        if (boxes.isEmpty) return;
        final top = text.localToGlobal(boxes.first.toRect().topLeft, ancestor: screen).dy;
        if (top >= 0 && top + boxes.first.toRect().height <= screen.size.height) return;
        final position = scroll.position;
        position.jumpTo((position.pixels + top - screen.size.height * .3).clamp(position.minScrollExtent, position.maxScrollExtent));
      })
      ..scheduleFrame();
  }

  int passageAt(double t) {
    for (var i = m.turns.length - 1; i >= 0; i--) {
      if ((m.turns[i]['start'] as num) <= t + 0.05) return i;
    }
    return -1;
  }

  final spot = ValueNotifier<Spot>((passage: -1, word: -1));

  /// The passage at [t], and the last of its words that has started (until the next one starts).
  Spot spotAt(double t) {
    final i = passageAt(t);
    if (i < 0 || i >= words.length) return (passage: i, word: -1);
    final ws = words[i];
    for (var k = ws.length - 1; k >= 0; k--) {
      if (t < (ws[k]['t'] as num).toDouble() - 0.02) continue;
      final over = k == ws.length - 1 && t >= (ws[k]['end'] as num).toDouble() + 0.3;
      return (passage: i, word: over ? -1 : k);
    }
    return (passage: i, word: -1);
  }

  void _onPlayer() {
    if (!mounted || askingIn != null) return; // a question is played: the transcript stays where it is
    spot.value = player.playing || player.position > 0 ? spotAt(player.position) : (passage: -1, word: -1);
    if (!player.playing) return;
    final i = spot.value.passage;
    if (!follow) {
      if (_atMatch) return;
      // scrolled away: follow again once the part being played is back on screen
      final back = positions.itemPositions.value.any((p) => p.index == i + _header && p.itemLeadingEdge >= 0 && p.itemTrailingEdge <= 1);
      if (!back) return;
      follow = true;
      lastFollowed = i;
      return;
    }
    if (i < 0 || i == lastFollowed) return;
    lastFollowed = i;
    final visible = positions.itemPositions.value.any((p) => p.index == i + _header && p.itemLeadingEdge >= 0 && p.itemTrailingEdge <= 1);
    if (!visible && items.isAttached) items.scrollTo(index: i + _header, duration: const Duration(milliseconds: 300), alignment: 0.2);
  }

  void playFrom(double t, {bool follow = true}) {
    this.follow = follow;
    _atMatch = false;
    lastFollowed = -1;
    if (m.playable != null) {
      player.playFrom(t);
    } else {
      final i = passageAt(t);
      if (i >= 0 && items.isAttached) {
        items.scrollTo(index: i + _header, duration: const Duration(milliseconds: 300), alignment: 0.2);
      }
    }
  }

  String asText() => exportMarkdown(m, longDate, hour12);

  void toast(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(shortMessage(context, text));

  Future<void> passageMenu(Map<String, dynamic> turn, Offset at) async {
    final screen = Overlay.of(context).context.findRenderObject() as RenderBox;
    final canEdit = _canEdit, spk = (turn['spk'] as num).toInt(), who = m.nameOf(spk);
    PopupMenuItem<_PassageAction> item(_PassageAction value, String label, {bool edits = true}) =>
        PopupMenuItem(value: value, enabled: canEdit || !edits, child: Text(label));
    final action = await showMenu<_PassageAction>(
      context: context,
      position: RelativeRect.fromRect(screen.globalToLocal(at) & Size.zero, Offset.zero & screen.size),
      items: [
        item(_PassageAction.name, nameIsSure(m, spk) ? 'Change name' : m.names['$spk'] == who ? 'Is this $who?' : 'Name $who'),
        const PopupMenuDivider(),
        item(_PassageAction.copy, 'Copy text', edits: false),
        item(_PassageAction.copyQuote, 'Copy with name and time', edits: false),
        const PopupMenuDivider(),
        item(_PassageAction.followUp, 'Add to follow-ups'),
        item(_PassageAction.decision, 'Add to decisions'),
        item(_PassageAction.myNotes, 'Add to my notes'),
        const PopupMenuDivider(),
        item(_PassageAction.someoneElse, 'Someone else said this'),
        item(_PassageAction.partSomeoneElse, 'Someone else said part of this'),
        item(_PassageAction.correct, 'Correct words'),
      ],
    );
    if (action != null) await _act(turn, action);
  }

  /// [passage]: as it was when the menu or the dialog opened. Since then the transcript may have been read again, after a
  /// change made just before, say: the passage can have another number, another voice, or be gone.
  Future<void> _act(Map<String, dynamic> passage, _PassageAction action) async {
    if (const {_PassageAction.someoneElse, _PassageAction.partSomeoneElse, _PassageAction.correct}.contains(action)) {
      for (Future<void>? read; read != _reading;) {
        await (read = _reading);
      }
    }
    if (!mounted || !_onTop) return; // a second click while the words were read
    final i = m.turns.indexWhere((t) => t['start'] == passage['start'] && t['text'] == passage['text']);
    if (i < 0) return toast('This passage changed meanwhile. Try again.');
    final turn = m.turns[i], text = turn['text'] as String;
    switch (action) {
      case _PassageAction.name:
        return nameSpeaker((turn['spk'] as num).toInt(), passage: turn);
      case _PassageAction.copy:
        Clipboard.setData(ClipboardData(text: text));
        return toast('Text copied');
      case _PassageAction.copyQuote:
        Clipboard.setData(ClipboardData(text: _quote(i, text, (turn['start'] as num).toDouble())));
        return toast('Text copied with name and time');
      case _PassageAction.followUp:
        return _addToSummary(i, MeetingNoteKind.action, 'follow-ups');
      case _PassageAction.decision:
        return _addToSummary(i, MeetingNoteKind.decision, 'decisions');
      case _PassageAction.myNotes:
        return _addToMyNotes(i);
      case _PassageAction.someoneElse:
      case _PassageAction.partSomeoneElse:
      case _PassageAction.correct:
        final ws = i < words.length ? words[i] : const <Map<String, dynamic>>[];
        if (ws.isEmpty || !canEditMeeting) return toast('This passage cannot be changed right now. Try again in a moment.');
        if (action == _PassageAction.correct) return editPassage(i, ws);
        if (action == _PassageAction.partSomeoneElse) return setState(() => picking = true);
        return giveWords(offsets[i], offsets[i] + ws.length - 1, 'this passage', passage: turn);
    }
  }

  String _quote(int i, String text, double start) =>
      '${m.nameOf((m.turns[i]['spk'] as num).toInt())} (${clock(start)}): $text';

  /// The words to add, and when they were said: all of a short passage, or the sentence picked from a long one.
  Future<(String, double)?> _partOf(int i) async {
    final text = m.turns[i]['text'] as String, start = (m.turns[i]['start'] as num).toDouble();
    final sentences = RegExp(r'\S.*?(?:[.!?]+(?=\s|$)|$)', dotAll: true).allMatches(text).toList();
    if (text.length <= 240 || sentences.length < 2) return (text.trim(), start);
    final at = await showDialog<int>(
      context: context,
      builder: (dialog) => SimpleDialog(title: const Text('Which part?'), children: [
        SimpleDialogOption(onPressed: () => Navigator.pop(dialog, -1), child: const Text('All of it')),
        for (final (n, sentence) in sentences.indexed)
          SimpleDialogOption(onPressed: () => Navigator.pop(dialog, n), child: Text(sentence[0]!.trim())),
      ]),
    );
    if (at == null) return null;
    if (at < 0) return (text.trim(), start);
    final word = ' '.allMatches(text.substring(0, sentences[at].start)).length;
    final said = i < words.length && word < words[i].length ? (words[i][word]['t'] as num).toDouble() : start;
    return (sentences[at][0]!.trim(), said);
  }

  Future<void> _addToSummary(int i, MeetingNoteKind kind, String where) async {
    final meeting = m, key = '${(m.turns[i]['spk'] as num).toInt()}';
    final part = await _partOf(i);
    if (part == null) return;
    final (text, start) = part;
    // A name the app only suggests is not put on anything.
    final known = !meeting.guessed.containsKey(key) || meeting.automatic.contains(key);
    final name = known && (meeting.names[key]?.isNotEmpty ?? false) ? meeting.names[key] : null;
    final followUp = kind == MeetingNoteKind.action;
    late String id;
    MeetingNoteExcerpt? before;
    _change(
      () {
        final lines = readMeetingNotes(meeting)?.excerpts ?? const <MeetingNoteExcerpt>[];
        if (lines.any((line) =>
            line.start == start && line.sourceText == text && line.kind == kind && line.touched && !line.removed)) {
          return false;
        }
        id = addMeetingNote(meeting,
            kind: kind,
            text: text,
            start: start,
            sourceText: text,
            speaker: name,
            owner: followUp && _speakingForSelf.hasMatch(text) ? name : null,
            due: followUp ? dueDayIn(text, meeting.started) : null).excerpts.last.id;
        before = lines.where((line) => line.id == id).firstOrNull;
        return true;
      },
      done: 'Added to $where',
      already: 'Already in $where',
      undo: () => editMeetingNotes(meeting, (now) => now?.copyWith(excerpts: [
        for (final line in now.excerpts)
          if (line.id != id) line else ?before,
      ])),
    );
  }

  Future<void> _addToMyNotes(int i) async {
    final meeting = m;
    final part = await _partOf(i);
    if (part == null) return;
    final line = _quote(i, part.$1, part.$2);
    _change(
      () {
        editMeetingNotes(meeting, (now) {
          final notes = now ?? generateMeetingNotes(meeting);
          return notes.copyWith(personalNotes: [notes.personalNotes.trimRight(), line].where((s) => s.isNotEmpty).join('\n'));
        });
        return true;
      },
      done: 'Added to my notes',
      undo: () => editMeetingNotes(meeting, (now) {
        final at = now?.personalNotes.lastIndexOf(line) ?? -1;
        if (at < 0) return null; // changed by hand since: leave it alone
        final notes = now!.personalNotes;
        return now.copyWith(personalNotes: (notes.substring(0, at) + notes.substring(at + line.length)).trim());
      }),
    );
  }

  /// Save an addition and offer Undo. [save] returns false when there was nothing to add.
  void _change(bool Function() save, {required String done, required void Function() undo, String already = ''}) {
    if (!canEditMeeting) return toast(_busy);
    final changed = widget.onChanged, messenger = ScaffoldMessenger.of(context);
    void failed() => messenger.showSnackBar(shortMessage(messenger.context, 'Could not save the change. Try again.'));
    try {
      if (!save()) return toast(already);
    } catch (_) {
      return failed();
    }
    changed();
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(_undoBar(messenger.context, done, () {
        try {
          undo();
        } catch (_) {
          return failed();
        }
        changed();
      }));
  }

  SnackBar _undoBar(BuildContext context, String done, VoidCallback undo) =>
      shortMessage(context, done, undo: undo, duration: const Duration(seconds: 6));

  Future<void> editPassage(int i, List<Map<String, dynamic>> passageWords) async {
    final first = offsets[i];
    final expected = [for (final word in passageWords) word['w'] as String];
    final folder = m.folder;
    var replacement = expected.join(' ');
    List<String> typed() => replacement.trim().split(RegExp(r'\s+'));
    final updated = await showDialog<String>(
      context: context,
      builder: (dialog) => StatefulBuilder(builder: (dialog, set) {
        final now = typed().length, fits = now == expected.length;
        return AlertDialog(
          title: const Text('Correct words'),
          scrollable: true,
          content: SizedBox(
            width: 460,
            child: TextFormField(
              initialValue: replacement,
              autofocus: true,
              minLines: 2,
              maxLines: 8,
              decoration: InputDecoration(
                labelText: 'What was said',
                helperText: 'Keep the same number of words, so each one still matches the recording.',
                helperMaxLines: 4,
                errorText: fits ? null : 'There were ${expected.length} words and now there are $now. Make them equal to save.',
                errorMaxLines: 4,
              ),
              onChanged: (value) => set(() => replacement = value),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
            FilledButton(onPressed: fits ? () => Navigator.pop(dialog, typed().join(' ')) : null, child: const Text('Save')),
          ],
        );
      }),
    );
    if (updated == null || mounted && !canEditMeeting) return;
    try {
      await correctWords(folder, first, expected, updated);
      widget.onChanged();
      if (mounted) toast('Transcript corrected');
    } on FormatException catch (error) {
      if (mounted) toast(error.message);
    } on FileSystemException catch (error) {
      final problem = plainError('The correction was not saved.', error);
      if (mounted) toast(problem);
    }
  }

  /// Phones and iPads keep meetings in the app's own storage, out of reach of other apps: Share
  /// hands the transcript (as text and a .md file) and, if asked, the recording to the system's
  /// share sheet (Gmail, Drive, Files, AirDrop...). [origin] anchors the iPad's popover.
  Future<void> share({required bool recording, Rect? origin}) async {
    final files = <XFile>[];
    String? text;
    if (m.ready) {
      text = asText();
      final dir = await getTemporaryDirectory();
      final safe = m.title.replaceAll(RegExp(r'[^\p{L}\p{N} _.-]+', unicode: true), '-').trim();
      final md = File(pth.join(dir.path, '${safe.isEmpty ? 'transcript' : safe}.md'))..writeAsStringSync(text);
      files.add(XFile(md.path, mimeType: 'text/markdown'));
    }
    final audio = m.playable;
    if (recording && audio != null) {
      files.add(XFile(audio, mimeType: audio.endsWith('.flac') ? 'audio/flac' : 'audio/wav'));
    }
    if (files.isEmpty) return toast('There is nothing to share yet.');
    try {
      await SharePlus.instance.share(ShareParams(
          files: files, text: recording ? null : text, subject: m.title, sharePositionOrigin: origin));
    } catch (e) {
      toast(plainError('Nothing was shared.', e));
    }
  }

  Future<void> openFolder() async {
    if (!await launchUrl(Uri.file(m.folder))) toast('The folder did not open. You can find it here: ${m.folder}');
  }

  Future<void> moveToTrash() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Move "${m.title}" to the Trash?'),
        content: Text(onMobile
            ? 'The audio and transcript are deleted from this device.'
            : 'The audio and transcript go to the Trash. You can restore them from there.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error),
              onPressed: () => Navigator.pop(c, true),
              child: Text(onMobile ? 'Delete' : 'Move to Trash')),
        ],
      ),
    );
    if (yes != true) return;
    await player.unload();
    final error = await trash(m.folder);
    if (error != null) {
      if (!mounted) return;
      toast(error);
      player.load(m.playable); // still here: it can play again
    } else {
      widget.onDeleted();
    }
  }

  void commitTitle() {
    final renamed = title.text.trim(), changed = renamed.isNotEmpty && renamed != m.title;
    if (changed && !canEditMeeting) {
      return setState(() { // the field stays and says why
        _elsewhere = workingOn(m.folder) != null;
        _titleWaits = true;
      });
    }
    setState(() => editingTitle = _titleWaits = false);
    if (!changed) return;
    try {
      setTitle(m, renamed);
      if (File(pth.join(m.folder, 'transcript.json')).existsSync()) render(m.folder); // written since [m] was read, perhaps
      widget.onChanged();
    } catch (e) {
      toast(plainError('The title was not saved.', e));
    }
  }

  void openTranscriptFrom(double seconds) {
    show(_MeetingPage.transcript);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || page != _MeetingPage.transcript) return;
      final index = passageAt(seconds);
      if (index >= 0 && items.isAttached) {
        items.jumpTo(index: index + _header, alignment: 0.2);
      }
      playFrom(seconds);
    });
  }

  Widget meetingMenu(BuildContext context) => Builder(builder: (anchor) {
    return PopupMenuButton<_MeetingAction>(
      tooltip: 'More meeting actions',
      onSelected: (action) {
        switch (action) {
          case _MeetingAction.rename:
            setState(() => editingTitle = true);
          case _MeetingAction.copyTranscript:
            Clipboard.setData(ClipboardData(text: asText()));
            toast('Transcript copied');
          case _MeetingAction.shareTranscript:
          case _MeetingAction.shareRecording:
            final box = anchor.findRenderObject() as RenderBox?;
            final origin = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
            share(recording: action == _MeetingAction.shareRecording, origin: origin);
          case _MeetingAction.redoSpeakers:
            widget.onRespeak();
          case _MeetingAction.checkVoices:
            checkVoices();
          case _MeetingAction.undoCheck:
            widget.onUndoCheck?.call();
          case _MeetingAction.addRecording:
            widget.onAddSecond();
          case _MeetingAction.related:
            widget.onOpenSeries?.call();
          case _MeetingAction.openFolder:
            openFolder();
          case _MeetingAction.delete:
            moveToTrash();
        }
      },
      itemBuilder: (_) => [
        if (widget.onBack != null)
          PopupMenuItem(value: _MeetingAction.rename, enabled: canEditMeeting, child: const Text('Rename meeting')),
        if (m.ready)
          const PopupMenuItem(value: _MeetingAction.copyTranscript, child: Text('Copy transcript')),
        if (onMobile && m.ready)
          const PopupMenuItem(value: _MeetingAction.shareTranscript, child: Text('Share transcript')),
        if (onMobile && m.playable != null)
          PopupMenuItem(
            value: _MeetingAction.shareRecording,
            child: Text(m.ready ? 'Share transcript and recording' : 'Share recording'),
          ),
        if (m.ready) ...[
          PopupMenuItem(value: _MeetingAction.redoSpeakers, enabled: canEditMeeting, child: const Text('Redo speakers')),
          if (widget.onCheckVoices != null)
            PopupMenuItem(value: _MeetingAction.checkVoices, enabled: canEditMeeting, child: const Text('Check who said what')),
          if (m.voiceCheck?.canUndo ?? false)
            PopupMenuItem(value: _MeetingAction.undoCheck, enabled: canEditMeeting, child: const Text('Undo the check')),
          PopupMenuItem(value: _MeetingAction.addRecording, enabled: canEditMeeting, child: const Text('Add second recording')),
        ],
        if (widget.onOpenSeries != null)
          PopupMenuItem(value: _MeetingAction.related, enabled: canEditMeeting, child: const Text('Related meetings')),
        if (!onMobile)
          const PopupMenuItem(value: _MeetingAction.openFolder, child: Text('Open folder')),
        PopupMenuItem(value: _MeetingAction.delete, enabled: canEditMeeting, child: const Text('Delete meeting')),
      ],
    );
  });

  Widget meetingHeading(BuildContext context, _MeetingPage shown, {required bool compact, required bool tiny}) {
    final theme = Theme.of(context);
    Widget pageButton(String label, _MeetingPage value) => ChoiceChip(
      label: Text(label),
      selected: value == shown,
      showCheckmark: false,
      onSelected: (_) => show(value),
    );
    final pages = [
      if (m.ready) pageButton('Summary', _MeetingPage.summary),
      pageButton('Transcript', _MeetingPage.transcript),
      pageButton('Files & links', _MeetingPage.files),
    ];
    final page = widget.onBack != null, big = page ? theme.textTheme.titleLarge : theme.textTheme.headlineSmall;
    final large = page && MediaQuery.textScalerOf(context).scale(10) > 13;
    final about = Text(
      [page ? whenText(m.started) : '${longDate(m.started)}, ${hour12(m.started)}', lengthText(m.seconds), m.peopleText]
          .where((s) => s.isNotEmpty)
          .join(' · '),
      maxLines: compact ? 1 : null,
      overflow: compact ? TextOverflow.ellipsis : null,
      style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
    return Padding(
      padding: page ? const EdgeInsets.fromLTRB(4, 6, 4, 6) : const EdgeInsets.fromLTRB(24, 14, 16, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: page ? CrossAxisAlignment.start : CrossAxisAlignment.center, children: [
          if (page) BackButton(onPressed: widget.onBack),
          Expanded(
            child: editingTitle
                ? TextField(
                    controller: title,
                    autofocus: true,
                    style: big,
                    decoration: InputDecoration(
                      helperText: _canEdit ? null : 'The app is working on this meeting. The title is saved when that is done.',
                      helperMaxLines: 3,
                    ),
                    onChanged: (_) => _titleWaits = false,
                    onSubmitted: (_) => commitTitle(),
                    onTapOutside: (_) => commitTitle(),
                  )
                : Padding(
                    padding: EdgeInsets.only(top: page ? 10 : 0),
                    // With large text the title grows less than what is under it: its end says which meeting it is.
                    child: MediaQuery.withClampedTextScaling(
                      maxScaleFactor: 1.5,
                      child: Text(m.title, style: big, maxLines: compact && !large ? 1 : 2, overflow: TextOverflow.ellipsis),
                    ),
                  ),
          ),
          if (m.turns.isNotEmpty)
            IconButton(tooltip: _withKey('Find in transcript', Platform.isMacOS ? '⌘F' : 'Ctrl+F'), icon: const Icon(Icons.search), onPressed: findInTranscript),
          if (!editingTitle && !page)
            IconButton(
              tooltip: 'Rename meeting',
              icon: const Icon(Icons.edit_outlined),
              onPressed: _canEdit ? () => setState(() => editingTitle = true) : null,
            ),
          meetingMenu(context),
          if (widget.onClose != null && !editingTitle)
            IconButton(
              tooltip: 'Close meeting',
              icon: const Icon(Icons.close),
              onPressed: widget.onClose,
            ),
        ]),
        if (!tiny) Padding(padding: EdgeInsets.symmetric(horizontal: page ? 12 : 0), child: about),
        SizedBox(height: page ? 6 : 10),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: page ? 12 : 0),
          child: tiny
              ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(spacing: 8, children: pages))
              : Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: pages),
        ),
      ]),
    );
  }

  Widget transcriptHeading(BuildContext context) {
    final brief = [for (final s in m.speakerOrder) if (m.isBrief(s, m.talk)) s];
    // Coughs and scraps can outnumber the people: a few are shown, more wait behind a button.
    final folded = brief.length > 3 && !_allVoices;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (m.speakerOrder.isNotEmpty)
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final s in m.speakerOrder)
            if (!folded || !brief.contains(s)) speakerChip(context, s),
          if (folded)
            ActionChip(
              tooltip: 'Voices heard for under 30 seconds',
              label: Text('Show ${brief.length} brief voices'),
              onPressed: () => setState(() => _allVoices = true),
            ),
        ]),
      if (m.speakerOrder.isNotEmpty) const Divider(height: 28),
      status(context),
      if (m.damaged && widget.job == null) ...[
        Text('The transcript of this meeting is damaged and cannot be read. '
            '${m.playable == null && m.audioToTranscribe == null ? 'There is no recording here to write it again from.' : 'The recording is still here, so the app can write the transcript again. It keeps the damaged file too.'}'),
        const SizedBox(height: 12),
        if (m.playable != null || m.audioToTranscribe != null)
          if (widget.missingModels.isNotEmpty)
            ?widget.getModels
          else
            FilledButton.icon(
                icon: const Icon(Icons.subtitles),
                label: const Text('Write the transcript again'),
                onPressed: _canEdit ? widget.onTranscribe : null),
      ] else if (m.ready && m.turns.isEmpty) const Text('No speech was found in this recording.'),
      voiceLine(context),
    ]);
  }

  /// One quiet line above the passages: that the app can check who said what, then what it still wants to know.
  Widget voiceLine(BuildContext context) {
    final check = m.voiceCheck, open = check?.questions.length ?? 0, sound = m.playable != null;
    final offer = check == null && widget.onCheckVoices != null && m.speakerOrder.length > 2 && sound && widget.missingModels.isEmpty;
    if (_lineAway || widget.job != null || m.working != null || open == 0 && !offer) return const SizedBox.shrink();
    final passages = open == 1 ? '1 passage' : '$open passages';
    final (text, label, action) = offer
        ? ('Passages under the wrong name? The app can check and move them ($_checkTime).', 'Check now', checkVoices)
        : !sound
        ? ('The app is not sure who said $passages. Perhaps you can tell.', 'Show me', answerQuestions)
        : ('$passages ${open == 1 ? 'needs' : 'need'} your ear: the app is not sure who said ${open == 1 ? 'it' : 'them'}.', 'Listen', answerQuestions);
    return Container(
      constraints: const BoxConstraints(maxWidth: _readingWidth),
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Container(
            constraints: const BoxConstraints(minHeight: 40), // level with the button beside it
            alignment: AlignmentDirectional.centerStart,
            child: Wrap(spacing: 12, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text(text),
              FilledButton.tonal(onPressed: _canEdit ? action : null, child: Text(label)),
            ]),
          ),
        ),
        IconButton(tooltip: 'Don’t ask again', icon: const Icon(Icons.close), onPressed: _canEdit ? () => _closeLine(offer) : null),
      ]),
    );
  }

  /// Listening to the recording is nearly all of it: a second for two minutes of it on a computer with six threads
  /// (measured), twice that is a guess for a tablet.
  String get _checkTime {
    final seconds = (m.seconds ?? 0) / (onMobile ? 60 : 120) * 6 / Platform.numberOfProcessors.clamp(2, 6);
    final minutes = (seconds / 60).round();
    return minutes < 1 ? 'less than a minute' : 'about $minutes ${minutes == 1 ? 'minute' : 'minutes'}';
  }

  /// Put the line away in this meeting for good, or bring it back. Tells whether that was saved.
  bool _setLineAway(bool away) {
    setState(() => _lineAway = away);
    try {
      putVoiceLineAway(m.folder, away);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _closeLine(bool offer) {
    if (!_setLineAway(true)) return toast('This could not be saved, so the line will be back.');
    final folder = m.folder, changed = widget.onChanged;
    changed();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(_undoBar(
          context,
          offer ? 'You can still do this later: Check who said what in the ⋮ menu.' : 'You will not be asked about this meeting again.', () {
        // Perhaps another meeting is on the screen by now.
        try {
          mounted && m.folder == folder ? _setLineAway(false) : putVoiceLineAway(folder, false);
        } catch (_) {}
        changed();
      }));
  }

  void checkVoices() {
    if (!canEditMeeting) return toast(_busy);
    if (_lineAway) _setLineAway(false); // somebody who asks for it wants to see what comes out
    // Its progress is shown at the top of the transcript. What is being read stays where it is.
    final top = page == _MeetingPage.transcript && positions.itemPositions.value.any((p) => p.index < _header);
    if (!top) toast('$checkingVoices. That takes $_checkTime, and you can keep reading.');
    widget.onCheckVoices!();
  }

  /// Ask what the check could not tell. The window reads the transcript itself: here it is read again when that closes.
  Future<void> answerQuestions() async {
    if (!canEditMeeting) return toast(_busy);
    final folder = m.folder, messenger = ScaffoldMessenger.of(context), changed = widget.onChanged, learn = widget.onLearn;
    final isFree = widget.isFree;
    bool free() => mounted ? canEditMeeting : (isFree?.call() ?? workingOn(folder) == null);
    messenger.clearSnackBars(); // behind the window nobody can press them
    final (:saved, :done, :problem) = await askWhoSaidIt(context, m, player, free: free, often: widget.people?.call() ?? const []);
    if (problem != null) messenger.showSnackBar(shortMessage(messenger.context, problem));
    if (!saved && problem == null) return;
    changed(); // also what somebody else changed meanwhile
    if (saved) learn();
    if (!done) return;
    messenger.showSnackBar(_undoBar(messenger.context, 'That was the last one. Thank you.', () {
      if (free() ? takeBackVoiceAnswer(folder) : _busy case final error?) {
        messenger.showSnackBar(shortMessage(messenger.context, error));
        return;
      }
      changed();
      learn();
    }));
  }

  String _thinks(int s) => 'The app thinks this is ${m.nameOf(s)}. Confirm or change the name.';

  Widget speakerChip(BuildContext context, int s) {
    final seconds = m.talk[s] ?? 0, brief = m.isBrief(s, m.talk);
    final automatic = m.automatic.contains('$s'), suggested = m.guessed.containsKey('$s') && !automatic;
    final unnamed = m.names['$s']?.isEmpty ?? true;
    return ActionChip(
      tooltip: automatic
          ? 'Matched by voice from earlier meetings. Change the name if it is wrong.'
          : suggested
          ? _thinks(s)
          : brief
          ? 'Heard for under 30 seconds: often a cough or a few words.'
          : unnamed
          ? 'Say who this is'
          : 'Change this name',
      onPressed: m.ready && _canEdit ? () => nameSpeaker(s) : null,
      avatar: CircleAvatar(backgroundColor: speakerColor(context, m.speakerOrder.indexOf(s)), radius: 6),
      label: Text([
        '${m.nameOf(s)}${suggested ? '?' : ''}',
        if (unnamed && !brief) 'Name this voice',
        seconds < 60 ? '${seconds.round()} s' : '${(seconds / 60).round()} min',
      ].join(' · '), overflow: TextOverflow.ellipsis),
      labelStyle: brief ? TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant) : null,
    );
  }

  Widget filesAndLinks(BuildContext context) {
    // The button goes under the text where they do not fit side by side.
    Widget section(String title, String text, Widget button) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 16, runSpacing: 8, children: [
        Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          Text(text, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ]),
        button,
      ]),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 36),
      children: [
        section(
          'My notes',
          'Notes and marked moments, with their time.',
          BookmarksButton(
            folder: m.folder,
            position: () => player.path != null && player.path == m.playable ? player.position : null,
            canEdit: () => canEditMeeting,
            onJump: openTranscriptFrom,
            onChanged: widget.onChanged,
          ),
        ),
        const Divider(),
        section(
          'Files',
          'Add an agenda, document, or image.',
          MeetingAttachmentsButton(folder: m.folder, canEdit: () => canEditMeeting, onChanged: widget.onChanged),
        ),
        const Divider(),
        section(
          'Calendar event',
          'Match this recording to a calendar invitation.',
          OutlinedButton(
            onPressed: _canEdit
                ? () => showCalendarMatch(context, meeting: m, onChanged: () async => widget.onChanged())
                : null,
            child: const Text('Match event'),
          ),
        ),
      ],
    );
  }

  Widget playBar(BuildContext context) {
    final len = _length, ready = player.path != null, scheme = Theme.of(context).colorScheme;
    const digits = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);
    String speed(double s) => '${s == s.roundToDouble() ? s.round() : s}x';
    final slider = MergeSemantics(
      child: Semantics(
        label: 'Place in the recording',
        child: Slider(
          value: player.position.clamp(0, len <= 0 ? 1 : len).toDouble(),
          max: len <= 0 ? 1 : len,
          semanticFormatterCallback: (v) => '${clock(v)} of ${clock(len)}',
          onChanged: ready ? player.seek : null,
        ),
      ),
    );
    final buttons = [
      IconButton(tooltip: _withKey('Back 10 seconds', 'Left'), icon: const Icon(Icons.replay_10), onPressed: ready ? () => skip(-10) : null),
      IconButton.filled(
        tooltip: _withKey(player.playing ? 'Pause' : 'Play', 'Space'),
        iconSize: 32,
        icon: Icon(player.playing ? Icons.pause : Icons.play_arrow),
        onPressed: ready ? togglePlay : null,
      ),
      IconButton(tooltip: _withKey('Forward 10 seconds', 'Right'), icon: const Icon(Icons.forward_10), onPressed: ready ? () => skip(10) : null),
    ];
    final faster = PopupMenuButton<double>(
      tooltip: 'Playback speed',
      initialValue: player.speed,
      onSelected: player.setSpeed,
      itemBuilder: (_) => [for (final s in Player.speeds) PopupMenuItem(value: s, child: Text(speed(s)))],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 44),
        child: Center(widthFactor: 1, child: Text(speed(player.speed), style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w600))),
      ),
    );
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (player.error != null)
        Semantics(liveRegion: true, child: Text(player.error!, style: TextStyle(color: scheme.error))),
      LayoutBuilder(builder: (context, size) {
        // The slider says both times.
        Widget time(double seconds) => ExcludeSemantics(child: Text(clock(seconds), style: digits));
        final times = [time(player.position), Expanded(child: slider), time(len)];
        if (size.maxWidth >= MediaQuery.textScalerOf(context).scale(560)) {
          return Row(children: [...buttons, const SizedBox(width: 12), ...times, const SizedBox(width: 8), faster]);
        }
        return Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: times),
          // Play in the middle under the thumb, with the speed beside it.
          Row(children: [
            const Expanded(child: SizedBox()),
            ...buttons,
            Expanded(child: Align(alignment: Alignment.centerRight, child: faster)),
          ]),
        ]);
      }),
    ]);
  }

  Widget status(BuildContext context) {
    final theme = Theme.of(context), job = widget.job;
    if (job != null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${job.stage}… ${(job.fraction * 100).round()}%'),
        const SizedBox(height: 8),
        LinearProgressIndicator(value: job.fraction),
        const SizedBox(height: 8),
        Text(Platform.isIOS ? 'It carries on if you switch apps; iPadOS shows its progress.' : 'You can open other meetings or start another recording meanwhile.', style: theme.textTheme.bodySmall),
        const SizedBox(height: 16),
      ]);
    }
    if (m.working != null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(m.working == 'speakers'
            ? 'The speakers are being sorted out again in another window or app. The transcript updates here when that is done.'
            : 'This meeting is being transcribed in another window or app. The transcript appears here when it is done.'),
        const SizedBox(height: 8),
        const LinearProgressIndicator(),
        const SizedBox(height: 16),
      ]);
    }
    if (m.ready) return const SizedBox.shrink();
    final audio = m.audioToTranscribe;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(widget.error ?? 'The transcript has not been written yet.',
          style: widget.error == null ? null : TextStyle(color: theme.colorScheme.error)),
      const SizedBox(height: 12),
      if (audio == null)
        const Text("This meeting has no recording this app can read yet. Finish it in the desktop app.")
      else if (widget.missingModels.isNotEmpty)
        widget.getModels ?? const Text('The speech models are not on this device yet.')
      else
        FilledButton.icon(
            icon: const Icon(Icons.subtitles),
            label: Text(widget.error == null ? 'Finish transcript' : 'Try again'),
            onPressed: widget.onTranscribe),
      const SizedBox(height: 16),
    ]);
  }

  Widget passage(BuildContext context, int i, bool canEdit) {
    final t = m.turns[i], spk = (t['spk'] as num).toInt();
    final first = i < offsets.length ? offsets[i] : 0;
    final match = search.match, sure = nameIsSure(m, spk), who = m.nameOf(spk);
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _readingWidth),
        child: Passage(
          key: ValueKey(i),
          index: i,
          speaker: shownName(m, spk),
          nameTip: sure ? 'Change who said this' : who == m.names['$spk'] ? _thinks(spk) : 'Say who this is',
          onName: canEdit && !picking ? () => _act(t, sure && !_untimed ? _PassageAction.someoneElse : _PassageAction.name) : null,
          color: speakerColor(context, m.speakerOrder.indexOf(spk)),
          start: (t['start'] as num).toDouble(),
          text: t['text'] as String,
          words: i < words.length ? words[i] : const [],
          spot: spot,
          marked: anchor == null ? null : anchor! - first,
          matches: search.inPassage(i),
          match: match?.passage == i ? match : null,
          textKey: match?.passage == i ? _matchText : null,
          onPlay: playFrom,
          onPick: picking && canEdit ? (k) => pickWord(first + k) : null,
          onMenu: (at) => passageMenu(t, at),
        ),
      ),
    );
  }

  /// Says what to tap while the words someone else said are being chosen.
  Widget pickingStrip(BuildContext context) => ColoredBox(
    color: Theme.of(context).colorScheme.secondaryContainer,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 12, 4),
      child: Row(children: [
        Expanded(
          child: Semantics(
            liveRegion: true,
            child: Text(anchor == null ? 'Tap the first word they said.' : 'Now tap the last word they said.',
                style: TextStyle(color: Theme.of(context).colorScheme.onSecondaryContainer)),
          ),
        ),
        TextButton(onPressed: stopPicking, child: const Text('Cancel')),
      ]),
    ),
  );

  Widget transcript(BuildContext context) => ListenableBuilder(
    listenable: search,
    builder: (context, _) {
      final canEdit = _canEdit; // once here, not once per row
      return Column(children: [
        if (search.open) TranscriptSearchBar(search: search, readingFrom: _readingFrom, onClose: closeSearch),
        if (picking) pickingStrip(context),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (scroll) {
              if (scroll is UserScrollNotification) follow = false;
              if (scroll is ScrollStartNotification) _scroll = Scrollable.of(scroll.context!).position;
              return false;
            },
            child: ScrollablePositionedList.builder(
              itemScrollController: items,
              itemPositionsListener: positions,
              initialScrollIndex: place._top.clamp(0, m.turns.length),
              initialAlignment: place._topAt,
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 36),
              itemCount: _header + m.turns.length,
              itemBuilder: (context, i) => i < _header ? transcriptHeading(context) : passage(context, i - _header, canEdit),
            ),
          ),
        ),
      ]);
    },
  );

  @override
  Widget build(BuildContext context) {
    final shown = !m.ready && page == _MeetingPage.summary ? _MeetingPage.transcript : page;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): findInTranscript,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): findInTranscript,
      },
      child: Focus(
        focusNode: keys,
        autofocus: widget.onBack != null, // a page just opened has no focus yet for _takeKeys to find
        includeSemantics: false, // else a screen reader takes the whole page for one thing
        onKeyEvent: _playerKeys,
        child: Listener(
          onPointerUp: (_) => _takeKeys(),
          child: LayoutBuilder(builder: (context, size) {
            // A phone on its side, large text or an open keyboard leaves little room: the words come first.
            bool under(double height) => size.maxHeight < MediaQuery.textScalerOf(context).scale(height);
            final finding = search.open && shown == _MeetingPage.transcript;
            return Column(children: [
              if (!finding || !under(560)) ...[
                Semantics(container: true, child: meetingHeading(context, shown, compact: under(560), tiny: under(240))),
                const Divider(height: 1),
              ],
              Expanded(
                child: switch (shown) {
                  _MeetingPage.summary => MeetingSummary(
                    meeting: m,
                    canEdit: _canEdit,
                    onChanged: widget.onChanged,
                    onOpenSource: openTranscriptFrom,
                    onNameVoice: nameSpeaker,
                  ),
                  _MeetingPage.files => filesAndLinks(context),
                  _MeetingPage.transcript => transcript(context),
                },
              ),
              if (m.playable != null && !(finding && under(320)))
                KeepClear(
                  child: DecoratedBox(
                    decoration: BoxDecoration(border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant))),
                    child: SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                        child: ListenableBuilder(listenable: player, builder: (context, _) => playBar(context)),
                      ),
                    ),
                  ),
                ),
            ]);
          }),
        ),
      ),
    );
  }
}

/// "I'll send it", "Okay, so I can check": the speaker means themselves.
final _speakingForSelf = RegExp(
  r"^(?:(?:okay|ok|so|and|well|yes|yeah|sure|then|but|right|alright),? )*I\b",
  caseSensitive: false,
);

/// Where playback is: the passage, and the word in it (-1 between words).
typedef Spot = ({int passage, int word});

/// One person's turn. While a recording plays, the position changes ten times a second; a passage
/// draws itself again only when the word being played in it changes, not with every tick.
class Passage extends StatefulWidget {
  const Passage({
    super.key,
    required this.index,
    required this.speaker,
    required this.color,
    required this.start,
    required this.text,
    required this.words,
    required this.spot,
    required this.onPlay,
    required this.onMenu,
    this.matches = const [],
    this.match,
    this.textKey,
    this.marked,
    this.onPick,
    this.onName,
    this.nameTip = '',
  });
  final int index;
  final String speaker, text;
  final Color color;
  final double start;
  final List<Map<String, dynamic>> words; // empty until they are read
  final ValueListenable<Spot> spot;
  final List<TranscriptMatch> matches; // what the search found here
  final TranscriptMatch? match; // the one it is showing
  final Key? textKey;
  final int? marked; // first word of what someone else said, counted from this passage's first
  final void Function(double seconds) onPlay;
  final void Function(int word)? onPick;
  final void Function(Offset at) onMenu;
  final VoidCallback? onName; // null: nothing can be changed now
  final String nameTip;

  @override
  State<Passage> createState() => _PassageState();
}

class _PassageState extends State<Passage> {
  late int _lit = _word();
  late BuildContext _text;

  /// The word being played here (-1 between words), or -2 when playback is in another passage.
  int _word() => widget.spot.value.passage == widget.index ? widget.spot.value.word : -2;

  @override
  void initState() {
    super.initState();
    widget.spot.addListener(_moved);
  }

  @override
  void didUpdateWidget(Passage old) {
    super.didUpdateWidget(old);
    if (old.spot != widget.spot) {
      old.spot.removeListener(_moved);
      widget.spot.addListener(_moved);
    }
    _lit = _word();
    if (widget.onName == null) _over = false; // it is only text now, and nothing tells when the mouse leaves
  }

  void _moved() {
    final now = _word();
    if (now != _lit) setState(() => _lit = now);
  }

  @override
  void dispose() {
    widget.spot.removeListener(_moved);
    _tap?.dispose();
    super.dispose();
  }

  /// Play from the word that was tapped, or pick it. One detector finds the word from where the tap
  /// landed: a recognizer for each word cost most of the time a row took to build.
  void _tapped(TapUpDetails tap) {
    final paragraph = _text.findRenderObject() as RenderParagraph;
    final at = paragraph.getPositionForOffset(tap.localPosition).offset.clamp(0, widget.text.length);
    final word = ' '.allMatches(widget.text.substring(0, at)).length;
    if (widget.onPick != null) return widget.onPick!(word);
    widget.onPlay(word < widget.words.length ? (widget.words[word]['t'] as num).toDouble() : widget.start);
  }

  (int, int) _lettersOf(int word) {
    final parts = widget.text.split(' ');
    if (word >= parts.length) return (0, 0);
    final from = parts.take(word).fold(0, (n, part) => n + part.length + 1);
    return (from, from + parts[word].length);
  }

  /// The text, cut only where something in it is highlighted.
  List<TextSpan> _spans(ColorScheme scheme) {
    TextStyle on(Color back, Color letters) => TextStyle(backgroundColor: back, color: letters);
    final match = widget.match, marks = <(int, int, TextStyle)>[
      if (match != null) (match.start, match.end, on(scheme.tertiary, scheme.onTertiary)),
      if (_lit >= 0)
        if (_lettersOf(_lit) case (final from, final to)) (from, to, on(scheme.primaryContainer, scheme.onPrimaryContainer)),
      if (widget.marked case final word? when word >= 0)
        if (_lettersOf(word) case (final from, final to)) (from, to, on(scheme.secondaryContainer, scheme.onSecondaryContainer)),
      for (final m in widget.matches) (m.start, m.end, on(scheme.tertiaryContainer, scheme.onTertiaryContainer)),
    ];
    if (marks.isEmpty) return [TextSpan(text: widget.text)];
    final cuts = {0, widget.text.length, for (final (from, to, _) in marks) ...[from, to]}.toList()..sort();
    return [
      for (var i = 0; i + 1 < cuts.length; i++)
        TextSpan(
          text: widget.text.substring(cuts[i], cuts[i + 1]),
          style: marks.where((mark) => mark.$1 <= cuts[i] && mark.$2 >= cuts[i + 1]).firstOrNull?.$3,
        ),
    ];
  }

  bool _over = false; // the mouse is on the name
  TapGestureRecognizer? _tap; // of the name, once it is touched

  /// Who is speaking. A button to say so, as high as the row, without a Tab stop of its own: the menu has the same.
  /// Every row has one, so it is made of little and the mouse brings its tooltip: with an InkWell and a Tooltip a row
  /// took a quarter longer to build.
  Widget _speaker(double target) {
    final on = widget.onName != null;
    final name = ConstrainedBox(
      constraints: BoxConstraints(minWidth: target, minHeight: target),
      child: Align(
        alignment: Alignment.centerLeft,
        widthFactor: 1,
        child: Text(widget.speaker,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontWeight: FontWeight.w600, color: widget.color, decoration: on && _over ? TextDecoration.underline : null)),
      ),
    );
    if (!on) return name;
    return Semantics(
      container: true,
      button: true,
      label: widget.speaker,
      tooltip: widget.nameTip,
      onTap: widget.onName,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _over = true),
        onExit: (_) => setState(() => _over = false),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (down) => (_tap ??= TapGestureRecognizer())
            ..onTap = widget.onName
            ..addPointer(down),
          child: _over ? Tooltip(message: widget.nameTip, child: name) : name,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, playing = _lit != -2;
    final target = onMobile ? 44.0 : 36.0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GestureDetector(
        excludeFromSemantics: true, // the More button does the same
        onLongPressStart: (press) {
          Feedback.forLongPress(context);
          widget.onMenu(press.globalPosition);
        },
        onSecondaryTapUp: (tap) => widget.onMenu(tap.globalPosition),
        child: Container(
          decoration: BoxDecoration(
            color: playing ? scheme.primary.withValues(alpha: .08) : null,
            border: Border(left: BorderSide(color: playing ? widget.color : Colors.transparent, width: 4)),
          ),
          padding: const EdgeInsets.only(left: 10, bottom: 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(child: _speaker(target)),
              const SizedBox(width: 6),
              Tooltip(
                message: 'Play from here',
                child: InkWell(
                  onTap: () => widget.onPlay(widget.start),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: target, minHeight: target),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.play_arrow, size: 16, color: scheme.onSurfaceVariant),
                      Text(clock(widget.start), style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ]),
                  ),
                ),
              ),
              Builder(
                builder: (button) => Tooltip(
                  message: 'More for this passage',
                  child: InkResponse(
                    radius: 20,
                    onTap: () {
                      final box = button.findRenderObject() as RenderBox;
                      widget.onMenu(box.localToGlobal(box.size.bottomLeft(Offset.zero)));
                    },
                    child: SizedBox.square(dimension: target, child: Icon(Icons.more_horiz, size: 18, color: scheme.onSurfaceVariant)),
                  ),
                ),
              ),
            ]),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                excludeFromSemantics: true, // Play from here says it once, not once per word
                onTapUp: _tapped,
                child: Builder(builder: (context) {
                  _text = context;
                  return Text.rich(TextSpan(children: _spans(scheme)),
                      key: widget.textKey, style: theme.textTheme.bodyLarge?.copyWith(height: 1.5));
                }),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Before a damaged transcript is written again: it stays in the folder as transcript-damaged.json, with the
/// readable copy that belongs to it. Returns an error or null.
String? setDamagedAside(String folder) {
  try {
    if (readMeeting(Directory(folder))?.damaged != true) return 'This transcript can be read again.'; // sync brought it back
    File at(String name) => File(pth.join(folder, name));
    var kept = 'transcript-damaged';
    for (var n = 2; at('$kept.json').existsSync() || at('$kept.md').existsSync(); n++) {
      kept = 'transcript-damaged-$n';
    }
    if (at('transcript.md').existsSync()) at('transcript.md').copySync(at('$kept.md').path);
    at('transcript.json').renameSync(at('$kept.json').path);
    return null;
  } on FileSystemException {
    return 'Could not keep a copy of the damaged file, so nothing was changed. Check the free space and try again.';
  }
}

/// [text] in single quotes for PowerShell, which also ends such a text at a curly quote ("Sam’s files").
String powerShellText(String text) =>
    "'${text.replaceAllMapped(RegExp("['\u2018\u2019\u201A\u201B]"), (quote) => quote[0]! * 2)}'";

/// Move a folder to the system's Trash (desktop), or delete it (iPad, Android). Returns an error or null.
Future<String?> trash(String path) async {
  try {
    if (onMobile) {
      Directory(path).deleteSync(recursive: true);
      return null;
    }
    ProcessResult r;
    if (Platform.isLinux) {
      r = await Process.run('gio', ['trash', path]);
    } else if (Platform.isMacOS) {
      final escaped = path.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
      r = await Process.run('osascript', ['-e', 'tell application "Finder" to delete POSIX file "$escaped"']);
    } else {
      r = await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        "Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory(${powerShellText(path)},'OnlyErrorDialogs','SendToRecycleBin')"
      ]);
    }
    if (r.exitCode == 0) return null;
    throw ProcessException('trash', const [], '', r.exitCode);
  } catch (e) {
    return onMobile
        ? plainError('The meeting was not deleted.', e)
        : plainError('The meeting was not moved to the Trash.', e,
            next: 'Close other programs that use its files, then try again. You can also press Open folder and delete it there.');
  }
}
