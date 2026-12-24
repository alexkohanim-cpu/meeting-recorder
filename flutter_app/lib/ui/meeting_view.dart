import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:path/path.dart' as pth;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../engine/dates.dart';
import '../engine/job.dart';
import '../engine/library.dart';
import '../engine/naming.dart' show correctWords, render;
import '../record/player.dart';
import 'bookmarks.dart';
import 'calendar_match.dart';
import 'edit.dart';
import 'meeting_attachments.dart';
import 'meeting_notes.dart';
import 'paths.dart' show onMobile;


const speakerColors = [
  Color(0xFF1F5FA6), Color(0xFF00897B), Color(0xFFB4561E), Color(0xFF7B4BB0),
  Color(0xFF2E7D32), Color(0xFFAD2E5A), Color(0xFF5D6B7A), Color(0xFF8D6E00),
];

enum _MeetingPage { summary, transcript, files }
enum _MeetingAction { copyTranscript, shareTranscript, shareRecording, redoSpeakers, addRecording, openFolder, delete }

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
    required this.onAddSecond,
    required this.missingModels,
    required this.modelsFolder,
    this.onOpenSeries,
    this.onClose,
    this.sourcePassage,
    this.find,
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
  final VoidCallback? onOpenSeries, onClose;
  final bool libraryBusy;
  final VoidCallback onTranscribe, onChanged, onDeleted, onLearn, onRespeak, onAddSecond;
  final ({double seconds, int serial})? sourcePassage;

  /// What the library search was looking for when this meeting was opened from its results.
  final String? find;

  @override
  State<MeetingView> createState() => _MeetingViewState();
}

class _MeetingViewState extends State<MeetingView> {
  final items = ItemScrollController();
  final positions = ItemPositionsListener.create();
  late List<List<Map<String, dynamic>>> words;
  late List<int> offsets; // index of each passage's first word in the meeting's word list
  int? anchor; // first word of a "Who said these words" range
  bool editingTitle = false;
  late final title = TextEditingController(text: widget.meeting.title);
  bool follow = true;
  _MeetingPage page = _MeetingPage.summary;
  int lastFollowed = -1;

  Meeting get m => widget.meeting;
  Player get player => widget.player;

  @override
  void initState() {
    super.initState();
    _words();
    player.load(m.playable);
    player.addListener(_onPlayer);
    _openSourcePassage();
  }

  @override
  void didUpdateWidget(MeetingView old) {
    super.didUpdateWidget(old);
    if (!identical(old.meeting, m)) {
      _words();
      if (spot.value.passage >= 0) spot.value = spotAt(player.position);
    }
    if (!editingTitle) title.text = m.title;
    if (old.sourcePassage != widget.sourcePassage) _openSourcePassage();
  }

  @override
  void dispose() {
    player.removeListener(_onPlayer);
    title.dispose();
    spot.dispose();
    super.dispose();
  }

  int get _header => 1;

  bool get canEditMeeting => mounted && !widget.libraryBusy && widget.job == null && m.working == null && workingOn(m.folder) == null;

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
    words = m.passageWords();
    offsets = [];
    var n = 0;
    for (final w in words) {
      offsets.add(n);
      n += w.length;
    }
  }

  List get allWords => [for (final w in words) ...w];

  Future<void> nameSpeaker(int spk) async {
    final name = await askSpeakerName(context, m, spk, play: (i, start) {
      if (items.isAttached) items.scrollTo(index: i + _header, duration: const Duration(milliseconds: 300), alignment: 0.15);
      playFrom(start);
    });
    if (name == null || !mounted) return;
    final error = renameSpeaker(m.folder, spk, name);
    if (error != null) return toast(error);
    widget.onChanged();
    widget.onLearn();
  }

  Future<void> giveWords(int first, int last, String what) async {
    final all = allWords;
    if (all.isEmpty) return;
    final pick = await pickSpeaker(context, m, all, first, last, what);
    if (pick == null || !mounted) return;
    final error = moveWords(m.folder, first, last, spk: pick.$1, name: pick.$2);
    if (error != null) return toast(error);
    widget.onChanged();
    widget.onLearn();
  }

  void wordMenu(int index) {
    if (anchor == null) {
      setState(() => anchor = index);
      toast('Now right-click (or long-press) the last of the words someone else said.');
      return;
    }
    final a = anchor!;
    setState(() => anchor = null);
    final first = a < index ? a : index, last = a < index ? index : a;
    giveWords(first, last, first == last ? 'this word' : 'these words');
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
    if (!mounted) return;
    spot.value = player.playing || player.position > 0 ? spotAt(player.position) : (passage: -1, word: -1);
    if (!player.playing) return;
    final i = spot.value.passage;
    if (!follow) {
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

  void playFrom(double t) {
    follow = true;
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

  void toast(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> editPassage(int i, List<Map<String, dynamic>> passageWords) async {
    final first = offsets[i];
    final expected = [for (final word in passageWords) word['w'] as String];
    final folder = m.folder;
    var replacement = expected.join(' ');
    final updated = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Correct transcript words'),
        content: SizedBox(
          width: 460,
          child: TextFormField(
            initialValue: replacement,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            decoration: const InputDecoration(helperText: 'Keep the same number of words for audio timing.'),
            onChanged: (value) => replacement = value,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialog, replacement), child: const Text('Save')),
        ],
      ),
    );
    if (updated == null || !canEditMeeting) return;
    try {
      await correctWords(folder, first, expected, updated);
      if (!mounted) return;
      widget.onChanged();
      toast('Transcript corrected');
    } on FormatException catch (error) {
      if (mounted) toast(error.message);
    } on FileSystemException {
      if (mounted) toast('Could not save the correction.');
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
      toast('Could not share: $e');
    }
  }

  Future<void> openFolder() async {
    if (!await launchUrl(Uri.file(m.folder))) toast('Could not open the folder: ${m.folder}');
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
      toast(error);
    } else {
      widget.onDeleted();
    }
  }

  void commitTitle() {
    setState(() => editingTitle = false);
    final renamed = title.text.trim();
    if (!canEditMeeting || renamed.isEmpty || renamed == m.title) return;
    try {
      setTitle(m, renamed);
      if (m.ready) render(m.folder);
      widget.onChanged();
    } catch (_) {
      toast('Could not save the title.');
    }
  }

  void openTranscriptFrom(double seconds) {
    setState(() => page = _MeetingPage.transcript);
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
          case _MeetingAction.addRecording:
            widget.onAddSecond();
          case _MeetingAction.openFolder:
            openFolder();
          case _MeetingAction.delete:
            moveToTrash();
        }
      },
      itemBuilder: (_) => [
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
          PopupMenuItem(value: _MeetingAction.addRecording, enabled: canEditMeeting, child: const Text('Add second recording')),
        ],
        if (!onMobile)
          const PopupMenuItem(value: _MeetingAction.openFolder, child: Text('Open folder')),
        PopupMenuItem(value: _MeetingAction.delete, enabled: canEditMeeting, child: const Text('Delete meeting')),
      ],
    );
  });

  Widget meetingHeading(BuildContext context, _MeetingPage shown) {
    final theme = Theme.of(context);
    Widget pageButton(String label, _MeetingPage value) => ChoiceChip(
      label: Text(label),
      selected: value == shown,
      showCheckmark: false,
      onSelected: (_) => setState(() => page = value),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 14, 16, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: editingTitle
                ? TextField(
                    controller: title,
                    autofocus: true,
                    style: theme.textTheme.headlineSmall,
                    onSubmitted: (_) => commitTitle(),
                    onTapOutside: (_) => commitTitle(),
                  )
                : Text(m.title, style: theme.textTheme.headlineSmall, maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
          if (!editingTitle)
            IconButton(
              tooltip: 'Rename meeting',
              icon: const Icon(Icons.edit_outlined),
              onPressed: canEditMeeting ? () => setState(() => editingTitle = true) : null,
            ),
          meetingMenu(context),
          if (widget.onClose != null && !editingTitle)
            IconButton(
              tooltip: 'Close meeting',
              icon: const Icon(Icons.close),
              onPressed: widget.onClose,
            ),
        ]),
        Text(
          ['${longDate(m.started)}, ${hour12(m.started)}', clock(m.seconds), m.peopleText]
              .where((s) => s.isNotEmpty)
              .join(' · '),
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (m.ready) pageButton('Summary', _MeetingPage.summary),
          pageButton('Transcript', _MeetingPage.transcript),
          pageButton('Files & links', _MeetingPage.files),
          if (widget.onOpenSeries != null)
            TextButton(
              onPressed: canEditMeeting ? widget.onOpenSeries : null,
              child: const Text('Follow-ups'),
            ),
        ]),
      ]),
    );
  }

  Widget transcriptHeading(BuildContext context) {
    final theme = Theme.of(context), order = m.speakerOrder, talk = m.talk;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (order.isNotEmpty)
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final s in order)
            Tooltip(
              message: m.automatic.contains('$s')
                  ? 'Automatically matched from multiple meetings. Tap to correct the name.'
                  : m.guessed.containsKey('$s')
                  ? 'The voice library suggests this name (match ${m.guessed['$s']!.toStringAsFixed(2)}).'
                  : m.isBrief(s, talk)
                      ? 'A brief voice: under 30 seconds of speech, often a cough or a scrap of someone else.'
                      : '',
              child: ActionChip(
                onPressed: m.ready && widget.job == null && m.working == null ? () => nameSpeaker(s) : null,
                avatar: CircleAvatar(backgroundColor: speakerColors[order.indexOf(s) % speakerColors.length], radius: 6),
                label: Text(m.guessed.containsKey('$s') && !m.automatic.contains('$s')
                    ? '${m.nameOf(s)} ?'
                    : m.isBrief(s, talk)
                        ? '${m.nameOf(s)} (${(talk[s] ?? 0).round()} s)'
                        : m.nameOf(s)),
                labelStyle: m.isBrief(s, talk) ? TextStyle(color: theme.colorScheme.onSurfaceVariant) : null,
              ),
            ),
        ]),
      if (order.isNotEmpty) const Divider(height: 28),
      status(context),
    ]);
  }

  Widget filesAndLinks() => ListView(
    padding: const EdgeInsets.fromLTRB(24, 12, 24, 36),
    children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Important moments'),
        subtitle: const Text('Save a timestamp and a note.'),
        trailing: BookmarksButton(
          folder: m.folder,
          position: () => player.path != null && player.path == m.playable ? player.position : null,
          canEdit: () => canEditMeeting,
          onJump: openTranscriptFrom,
          onChanged: widget.onChanged,
        ),
      ),
      const Divider(),
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Meeting files'),
        subtitle: const Text('Add an agenda, document, or image.'),
        trailing: MeetingAttachmentsButton(
          folder: m.folder,
          canEdit: () => canEditMeeting,
          onChanged: widget.onChanged,
        ),
      ),
      const Divider(),
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Calendar event'),
        subtitle: const Text('Match this recording to a calendar invitation.'),
        trailing: OutlinedButton(
          onPressed: canEditMeeting
              ? () => showCalendarMatch(context, meeting: m, onChanged: () async => widget.onChanged())
              : null,
          child: const Text('Match event'),
        ),
      ),
    ],
  );

  Widget playBar(BuildContext context) {
    final len = player.length > 0 ? player.length : (m.seconds ?? 0);
    return Row(children: [
      IconButton.filledTonal(
        tooltip: player.playing ? 'Pause' : 'Play',
        icon: Icon(player.playing ? Icons.pause : Icons.play_arrow),
        onPressed: player.path == null ? null : () => player.playing ? player.toggle() : playFrom(player.position),
      ),
      IconButton(
        tooltip: 'Back 10 seconds',
        icon: const Icon(Icons.replay_10),
        onPressed: player.path == null ? null : () => player.seek((player.position - 10).clamp(0, len <= 0 ? 0 : len).toDouble()),
      ),
      if (MediaQuery.sizeOf(context).width >= 480) IconButton(
        tooltip: 'Forward 10 seconds',
        icon: const Icon(Icons.forward_10),
        onPressed: player.path == null ? null : () => player.seek((player.position + 10).clamp(0, len <= 0 ? 0 : len).toDouble()),
      ),
      Expanded(
        child: Slider(
          value: player.position.clamp(0, len <= 0 ? 1 : len).toDouble(),
          max: len <= 0 ? 1 : len,
          onChanged: (v) => player.seek(v),
        ),
      ),
      Text('${clock(player.position)} / ${clock(len)}', style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
      if (player.error != null) Padding(padding: const EdgeInsets.only(left: 8), child: Tooltip(message: player.error!, child: const Icon(Icons.error_outline))),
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
      Text(widget.error == null ? 'The transcript has not been written yet.' : 'The transcript failed: ${widget.error}',
          style: widget.error == null ? null : TextStyle(color: theme.colorScheme.error)),
      const SizedBox(height: 12),
      if (audio == null)
        const Text("This meeting has no recording this app can read yet. Finish it in the desktop app.")
      else if (widget.missingModels.isNotEmpty)
        Text('The speech models are not on this device yet: press Download models at the top of the list.')
      else
        FilledButton.icon(
            icon: const Icon(Icons.subtitles),
            label: Text(widget.error == null ? 'Finish transcript' : 'Try again'),
            onPressed: widget.onTranscribe),
      const SizedBox(height: 16),
    ]);
  }

  Widget passage(BuildContext context, int i) {
    final t = m.turns[i], spk = (t['spk'] as num).toInt();
    final ws = i < words.length ? words[i] : const <Map<String, dynamic>>[];
    final first = i < offsets.length ? offsets[i] : 0;
    final idle = m.ready && widget.job == null && m.working == null;
    return Passage(
      key: ValueKey(i),
      index: i,
      speaker: m.nameOf(spk),
      color: speakerColors[m.speakerOrder.indexOf(spk) % speakerColors.length],
      start: (t['start'] as num).toDouble(),
      text: t['text'] as String,
      words: ws,
      spot: spot,
      marked: anchor == null ? null : anchor! - first,
      onPlay: playFrom,
      onWordMenu: idle ? (k) => wordMenu(first + k) : null,
      onGive: idle && ws.isNotEmpty ? () => giveWords(first, first + ws.length - 1, 'this passage') : null,
      onEdit: canEditMeeting ? () => editPassage(i, ws) : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final shown = !m.ready && page == _MeetingPage.summary ? _MeetingPage.transcript : page;
    return Column(children: [
      if (m.playable != null)
        Material(
          elevation: 1,
          child: Padding(padding: const EdgeInsets.fromLTRB(20, 6, 20, 6), child: ListenableBuilder(listenable: player, builder: (context, _) => playBar(context))),
        ),
      meetingHeading(context, shown),
      const Divider(height: 1),
      Expanded(
        child: switch (shown) {
          _MeetingPage.summary => MeetingSummary(
            meeting: m,
            canEdit: canEditMeeting,
            onChanged: widget.onChanged,
            onOpenSource: openTranscriptFrom,
          ),
          _MeetingPage.files => filesAndLinks(),
          _MeetingPage.transcript => NotificationListener<UserScrollNotification>(
            onNotification: (_) {
              follow = false;
              return false;
            },
            child: ScrollablePositionedList.builder(
              itemScrollController: items,
              itemPositionsListener: positions,
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 36),
              itemCount: _header + m.turns.length,
              itemBuilder: (context, i) => i < _header ? transcriptHeading(context) : passage(context, i - _header),
            ),
          ),
        },
      ),
    ]);
  }
}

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
    this.marked,
    this.onWordMenu,
    this.onGive,
    this.onEdit,
  });
  final int index;
  final String speaker, text;
  final Color color;
  final double start;
  final List<Map<String, dynamic>> words;
  final ValueListenable<Spot> spot;
  final int? marked; // first word of a "Who said these words" range, counted from this passage's first
  final void Function(double seconds) onPlay;
  final void Function(int word)? onWordMenu;
  final VoidCallback? onGive, onEdit;

  @override
  State<Passage> createState() => _PassageState();
}

class _PassageState extends State<Passage> {
  final _taps = <TapGestureRecognizer>[]; // one per word, kept while the passage is on screen
  late int _lit = _word();

  /// The word being played here: null when playback is in another passage, as -2.
  int _word() => widget.spot.value.passage == widget.index ? widget.spot.value.word : -2;

  @override
  void initState() {
    super.initState();
    widget.spot.addListener(_moved);
    _makeTaps();
  }

  @override
  void didUpdateWidget(Passage old) {
    super.didUpdateWidget(old);
    if (old.spot != widget.spot) {
      old.spot.removeListener(_moved);
      widget.spot.addListener(_moved);
    }
    _lit = _word();
    _makeTaps();
  }

  void _moved() {
    final now = _word();
    if (now != _lit) setState(() => _lit = now);
  }

  void _makeTaps() {
    while (_taps.length > widget.words.length) {
      _taps.removeLast().dispose();
    }
    while (_taps.length < widget.words.length) {
      final k = _taps.length;
      _taps.add(TapGestureRecognizer()..onTap = () => widget.onPlay((widget.words[k]['t'] as num).toDouble()));
    }
    for (var k = 0; k < _taps.length; k++) {
      _taps[k].onSecondaryTap = widget.onWordMenu == null ? null : () => widget.onWordMenu?.call(k);
    }
  }

  @override
  void dispose() {
    widget.spot.removeListener(_moved);
    for (final tap in _taps) {
      tap.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, ws = widget.words;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Container(
        decoration: BoxDecoration(border: Border(left: BorderSide(color: _lit == -2 ? Colors.transparent : widget.color, width: 3))),
        padding: const EdgeInsets.only(left: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Flexible(
              child: InkWell(
                onTap: widget.onGive,
                child: Tooltip(
                  message: 'Click to give this passage to someone else',
                  child: Text(widget.speaker,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, color: widget.color)),
                ),
              ),
            ),
            const SizedBox(width: 10),
            InkWell(
              onTap: () => widget.onPlay(widget.start),
              child: Tooltip(
                message: 'Play from here',
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.play_arrow, size: 16, color: theme.colorScheme.onSurfaceVariant),
                  Text(clock(widget.start), style: theme.textTheme.bodySmall),
                ]),
              ),
            ),
            if (ws.isNotEmpty)
              IconButton(
                tooltip: 'Correct transcript words',
                icon: const Icon(Icons.edit_outlined, size: 16),
                onPressed: widget.onEdit,
              ),
          ]),
          const SizedBox(height: 2),
          Text.rich(TextSpan(style: theme.textTheme.bodyLarge?.copyWith(height: 1.5), children: [
            if (ws.isEmpty) TextSpan(text: widget.text),
            for (var k = 0; k < ws.length; k++)
              TextSpan(
                text: '${ws[k]['w']}${k + 1 < ws.length ? ' ' : ''}',
                style: widget.marked == k
                    ? TextStyle(backgroundColor: scheme.tertiaryContainer, color: scheme.onTertiaryContainer)
                    : _lit == k
                        ? TextStyle(backgroundColor: scheme.primaryContainer, color: scheme.onPrimaryContainer)
                        : null,
                recognizer: _taps[k],
                mouseCursor: SystemMouseCursors.click,
              ),
          ])),
        ]),
      ),
    );
  }
}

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
      final escaped = path.replaceAll("'", "''");
      r = await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        "Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory('$escaped','OnlyErrorDialogs','SendToRecycleBin')"
      ]);
    }
    return r.exitCode == 0 ? null : 'Could not move it to the Trash: ${r.stderr}'.trim();
  } catch (e) {
    return 'Could not move it to the Trash: $e';
  }
}
