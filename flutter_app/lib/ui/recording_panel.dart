import 'dart:math' show max;
import 'package:flutter/semantics.dart' show SemanticsService;
import 'package:material_ui/material_ui.dart';
import '../engine/library.dart';
import '../engine/preview.dart';
import '../record/player.dart';
import '../record/recorder.dart';
import '../engine/mics.dart';
import 'live_notes.dart';
import 'record_bar.dart';

/// The recording under way. The clock and the level change many times a second and redraw only
/// themselves; the notes and the live text hear about their own changes.
class RecordingPanel extends StatefulWidget {
  const RecordingPanel({super.key, required this.recorder, required this.onStop, this.lines = const [], this.note, this.listening = false});
  final Recorder recorder;
  final VoidCallback onStop;
  final List<PreviewLine> lines;
  final String? note;
  final bool listening; // the live text is running

  @override
  State<RecordingPanel> createState() => _RecordingPanelState();
}

class _RecordingPanelState extends State<RecordingPanel> {
  final _field = GlobalKey(); // the field moves with its cursor and keyboard when the phone is turned

  Recorder get r => widget.recorder;
  LiveNotes get notes => LiveNotes.of(r);

  void _mark() {
    final made = notes.mark();
    if (made == null) return; // the notes say why
    SemanticsService.sendAnnouncement(View.of(context), 'Marked at ${clock(made.seconds)}', Directionality.of(context));
  }

  Widget _state(BuildContext context) {
    final (label, color) = recordingState(context, r);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(r.state == RecState.paused || r.interrupted ? Icons.pause : Icons.fiber_manual_record, size: 16, color: color),
      const SizedBox(width: 8),
      Flexible(child: Text(label, style: Theme.of(context).textTheme.titleMedium)),
    ]);
  }

  Widget _timer(BuildContext context, {required bool right}) => RepaintBoundary(
        child: ValueListenableBuilder<int>(
          valueListenable: r.elapsed,
          builder: (_, s, _) => FittedBox(
            fit: BoxFit.scaleDown,
            alignment: right ? Alignment.centerRight : Alignment.centerLeft,
            child: Text(clock(s.toDouble()),
                style: Theme.of(context).textTheme.displaySmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
          ),
        ),
      );

  Widget _meter() => RepaintBoundary(
        child: ValueListenableBuilder<double>(
            valueListenable: r.meter,
            builder: (_, level, _) => LevelMeter(level: r.state == RecState.recording ? level : 0)),
      );

  /// What the recorder has to say: a quiet line while all is well, a box when there is something to do.
  Widget _message(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    if (r.note.isEmpty) return const SizedBox.shrink();
    if (r.state == RecState.recording && !r.needsAttention) {
      return Text(r.note, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant));
    }
    final paused = r.state == RecState.paused && r.note.startsWith('Paused'); // else storage or the microphone stopped it
    final ink = paused ? scheme.onSurface : scheme.onErrorContainer;
    final others = [
      for (final m in r.listedMics) if (m.id != r.activeId) (m.id, m.label),
      for (final h in r.headsetChoices) if (h.id != r.chosen) (h.id, h.label),
    ];
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: paused ? scheme.surfaceContainerHighest : scheme.errorContainer, borderRadius: BorderRadius.circular(8)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(r.note, style: theme.textTheme.bodyMedium?.copyWith(color: ink)),
          // On a phone the list of microphones is on another page.
          if (r.note.startsWith('No sound') && others.isNotEmpty)
            MenuAnchor(
              menuChildren: [for (final (id, label) in others) MenuItemButton(onPressed: () => r.choose(id), child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 220), child: Text(label)))],
              builder: (_, menu, _) => TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: ink, minimumSize: const Size(0, 48), padding: const EdgeInsets.only(right: 12)),
                icon: const Icon(Icons.mic_none),
                label: const Text('Change microphone'),
                onPressed: () => menu.isOpen ? menu.close() : menu.open(),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _stop() => FilledButton.icon(
        style: FilledButton.styleFrom(minimumSize: const Size(0, 52), backgroundColor: recordRed, foregroundColor: Colors.white),
        icon: const Icon(Icons.stop),
        label: const Text('Stop and transcribe'),
        onPressed: widget.onStop,
      );

  static final _quiet = OutlinedButton.styleFrom(minimumSize: const Size(0, 48), padding: const EdgeInsets.symmetric(horizontal: 12));

  Widget _pause() {
    final paused = r.state == RecState.paused;
    return OutlinedButton.icon(
      style: _quiet,
      icon: Icon(paused ? Icons.fiber_manual_record : Icons.pause),
      label: Text(paused ? 'Resume' : 'Pause'),
      onPressed: paused ? r.resume : r.pause,
    );
  }

  Widget _markButton() => Tooltip(
        message: 'Saves this time in your notes. Add words now or later ($markKeys)',
        child: OutlinedButton.icon(
          style: _quiet,
          icon: const Icon(Icons.bookmark_add_outlined),
          label: const Text('Mark this moment'),
          onPressed: r.folder == null ? null : _mark,
        ),
      );

  Widget _consent(BuildContext context) => Text('Tell the room you are recording. California requires everyone\'s consent.',
      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant));

  /// The controls one under the other: a phone, or beside the notes on a phone turned on its side.
  Widget _controls(BuildContext context, {required bool large}) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (large) ...[_state(context), _timer(context, right: false)] else
          Row(children: [
            Expanded(flex: 3, child: _state(context)),
            const SizedBox(width: 12),
            Expanded(flex: 4, child: Align(alignment: Alignment.centerRight, child: _timer(context, right: true))),
          ]),
        const SizedBox(height: 8),
        _meter(),
        const SizedBox(height: 12),
        _stop(), // above the message, so it does not move under a finger when a warning comes up
        const SizedBox(height: 8),
        if (large) ...[_pause(), const SizedBox(height: 8), _markButton()] else
          Row(children: [Expanded(flex: 2, child: _pause()), const SizedBox(width: 8), Expanded(flex: 3, child: _markButton())]),
        const SizedBox(height: 10),
        _message(context),
        const SizedBox(height: 6),
        _consent(context),
      ]);

  /// The controls across the top of a larger window, with the notes and the live text under them.
  Widget _band(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            ConstrainedBox(constraints: const BoxConstraints(maxWidth: 240), child: _state(context)),
            _timer(context, right: false),
          ]),
          const SizedBox(width: 24),
          Expanded(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _message(context),
              const SizedBox(height: 8),
              _meter(),
              const SizedBox(height: 8),
            ]),
          ),
        ]),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [_stop(), _pause(), _markButton()]),
        const SizedBox(height: 8),
        _consent(context),
      ]);

  Widget _notesTitle(BuildContext context) => Text('My notes', style: Theme.of(context).textTheme.titleSmall);

  @override
  Widget build(BuildContext context) {
    final live = _LiveText(lines: widget.lines, note: widget.note, listening: widget.listening);
    return CallbackShortcuts(
      bindings: markShortcuts(_mark),
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(builder: (context, size) {
          final scale = MediaQuery.textScalerOf(context).scale(10) / 10;
          final wide = size.maxWidth / scale >= 600;
          // The window, not the space left: a keyboard opening must not rearrange the page under the field.
          final tall = MediaQuery.sizeOf(context).height >= 600;
          final room = size.maxHeight / scale, low = room < 240; // low: a keyboard over a phone on its side
          final field = LiveNoteField(key: _field, notes: notes, onMark: _mark, maxLines: low ? 1 : room < 420 ? 2 : 4);

          if (wide && tall) {
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: size.maxHeight * .6),
                child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(24, 20, 24, 12), child: _band(context)),
              ),
              const Divider(height: 1),
              Expanded(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(child: Padding(padding: const EdgeInsets.fromLTRB(24, 12, 16, 12), child: live)),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: CustomScrollView(slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 24, 12),
                        sliver: SliverToBoxAdapter(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [_notesTitle(context), const SizedBox(height: 12), field])),
                      ),
                      SliverPadding(padding: const EdgeInsets.fromLTRB(16, 0, 12, 12), sliver: LiveNoteList(notes: notes)),
                    ]),
                  ),
                ]),
              ),
            ]);
          }

          // A phone: the field stays at the bottom, on top of the keyboard, and the rest scrolls above it.
          Widget page({required bool controls}) => Column(children: [
                Expanded(
                  child: CustomScrollView(slivers: [
                    if (controls)
                      SliverPadding(
                          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                          sliver: SliverToBoxAdapter(child: _controls(context, large: scale > 1.3))),
                    SliverPadding(padding: const EdgeInsets.only(left: 20, right: 8), sliver: LiveNoteList(notes: notes, latest: 3)),
                    // The live text takes what is left of the screen, and never less than a few lines.
                    SliverLayoutBuilder(
                      builder: (_, c) => SliverToBoxAdapter(
                        child: SizedBox(
                          height: max(220, c.viewportMainAxisExtent - c.precedingScrollExtent),
                          child: Padding(padding: const EdgeInsets.fromLTRB(20, 12, 20, 8), child: live),
                        ),
                      ),
                    ),
                  ]),
                ),
                const Divider(height: 1),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: size.maxHeight - 1),
                  child: SingleChildScrollView(reverse: true, padding: EdgeInsets.fromLTRB(16, low ? 4 : 10, 16, low ? 4 : 10), child: field),
                ),
              ]);
          if (!wide) return page(controls: true);
          return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(
              width: 340,
              child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(20, 12, 20, 12), child: _controls(context, large: scale > 1.3)),
            ),
            const VerticalDivider(width: 1),
            Expanded(child: page(controls: false)),
          ]);
        }),
      ),
    );
  }
}

class _LiveText extends StatelessWidget {
  const _LiveText({required this.lines, required this.note, required this.listening});
  final List<PreviewLine> lines;
  final String? note;
  final bool listening;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), quiet = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Live text', style: theme.textTheme.titleSmall),
      if (note != null) Text(note!, style: quiet),
      const SizedBox(height: 8),
      Expanded(
        child: lines.isEmpty
            ? Align(
                alignment: Alignment.topLeft,
                child: Text(listening ? 'Words appear here a few seconds after someone speaks.' : '',
                    style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant)))
            : ListView.builder(
                reverse: true, // newest at the bottom, and it stays in view
                itemCount: lines.length,
                itemBuilder: (context, i) {
                  final line = lines[lines.length - 1 - i];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text.rich(TextSpan(children: [
                      if (line.name != null)
                        TextSpan(text: '${line.name}: ', style: TextStyle(fontWeight: FontWeight.w600, color: theme.colorScheme.primary)),
                      TextSpan(text: line.text),
                    ]), style: theme.textTheme.bodyLarge?.copyWith(height: 1.4)),
                  );
                },
              ),
      ),
    ]);
  }
}

class LevelMeter extends StatelessWidget {
  const LevelMeter({super.key, required this.level});
  final double level;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: 'Microphone level',
      excludeSemantics: true, // a number that changes ten times a second is noise to a screen reader
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          height: 12,
          child: LinearProgressIndicator(
            value: level,
            color: level > 0.9 ? scheme.error : scheme.primary, // too loud
            backgroundColor: scheme.surfaceContainerHighest,
          ),
        ),
      ),
    );
  }
}

/// capture.MicTest + judge_level: 5 seconds, a meter, a verdict, then it plays back.
class MicTestDialog extends StatefulWidget {
  const MicTestDialog({super.key, required this.recorder, required this.player});
  final Recorder recorder;
  final Player player;
  @override
  State<MicTestDialog> createState() => _MicTestDialogState();
}

class _MicTestDialogState extends State<MicTestDialog> {
  double level = 0;
  String? verdict;
  bool ok = false;
  List<double> samples = [];

  @override
  void initState() {
    super.initState();
    run();
  }

  Future<void> run() async {
    setState(() => verdict = null);
    final (s, error) = await widget.recorder.testMic(onLevel: (v) {
      if (mounted) setState(() => level = v);
    });
    if (!mounted) return;
    if (error != null && s.isEmpty) {
      setState(() => verdict = error);
      return;
    }
    final (good, sentence) = judgeLevel(s);
    setState(() {
      samples = s;
      ok = good && error == null;
      verdict = error == null ? sentence : '$error $sentence'; // the headset did not turn on: Auto was tested
      level = 0;
    });
    widget.player.playBytes(wavBytes(s));
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.recorder;
    return AlertDialog(
      title: Text('Testing ${r.wanted?.label ?? 'the microphone'}'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(verdict == null ? 'Talk normally for 5 seconds…' : samples.isEmpty ? 'Nothing was recorded.' : 'Playing it back.'),
          const SizedBox(height: 12),
          LevelMeter(level: level),
          if (verdict != null) ...[
            const SizedBox(height: 12),
            Text(verdict!, style: TextStyle(color: ok ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.error)),
          ],
        ]),
      ),
      actions: [
        if (verdict != null) TextButton(onPressed: () => widget.player.playBytes(wavBytes(samples)), child: const Text('Play again')),
        if (verdict != null) TextButton(onPressed: run, child: const Text('Test again')),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ],
    );
  }
}
