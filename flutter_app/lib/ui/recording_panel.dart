import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../engine/library.dart';
import '../engine/preview.dart';
import '../record/player.dart';
import '../record/recorder.dart';
import '../engine/mics.dart';
import 'bookmarks.dart';
import 'record_bar.dart';

class RecordingPanel extends StatelessWidget {
  const RecordingPanel({super.key, required this.recorder, required this.onStop, this.lines = const [], this.note, this.listening = false});
  final Recorder recorder;
  final VoidCallback onStop;
  final List<PreviewLine> lines;
  final String? note;
  final bool listening; // the live text is running

  Widget _controls(BuildContext context, VoidCallback bookmark, {required bool side}) {
    final r = recorder, theme = Theme.of(context), scheme = theme.colorScheme;
    final paused = r.state == RecState.paused;
    final (label, color) = recordingState(context, r);
    final calm = r.state == RecState.recording && !r.needsAttention;
    final state = Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(paused || r.interrupted ? Icons.pause : Icons.fiber_manual_record, size: 16, color: color),
      const SizedBox(width: 8),
      Flexible(child: Text(label, style: theme.textTheme.titleMedium)),
    ]);
    final timer = ValueListenableBuilder<int>(
      valueListenable: r.elapsed,
      builder: (_, s, _) => FittedBox(
        fit: BoxFit.scaleDown,
        alignment: side ? Alignment.centerLeft : Alignment.centerRight,
        child: Text(clock(s.toDouble()),
            style: (side ? theme.textTheme.displayLarge : theme.textTheme.displaySmall)
                ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
      ),
    );
    final stop = FilledButton.icon(
      style: FilledButton.styleFrom(minimumSize: const Size(0, 48), backgroundColor: recordRed, foregroundColor: Colors.white),
      icon: const Icon(Icons.stop),
      label: const Text('Stop and transcribe'),
      onPressed: onStop,
    );
    final pause = OutlinedButton.icon(
      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48), padding: const EdgeInsets.symmetric(horizontal: 12)),
      icon: Icon(paused ? Icons.fiber_manual_record : Icons.pause),
      label: Text(paused ? 'Resume' : 'Pause'),
      onPressed: paused ? r.resume : r.pause,
    );
    final mark = Tooltip(
      message: 'Save this moment to find it later (Ctrl+B or ⌘B)',
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48), padding: const EdgeInsets.symmetric(horizontal: 12)),
        icon: const Icon(Icons.bookmark_add_outlined),
        label: const Text('Bookmark'),
        onPressed: r.folder == null ? null : bookmark,
      ),
    );
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (side) ...[Align(alignment: Alignment.centerLeft, child: state), timer] else
        Row(children: [
          Expanded(flex: 3, child: state),
          const SizedBox(width: 12),
          Expanded(flex: 4, child: Align(alignment: Alignment.centerRight, child: timer)),
        ]),
      const SizedBox(height: 12),
      ValueListenableBuilder<double>(
          valueListenable: r.meter,
          builder: (_, level, _) => LevelMeter(level: r.state == RecState.recording ? level : 0)),
      const SizedBox(height: 10),
      if (calm)
        Text(r.note, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))
      else if (r.note.isNotEmpty)
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
              color: paused ? scheme.surfaceContainerHighest : scheme.errorContainer, borderRadius: BorderRadius.circular(8)),
          child: Text(r.note,
              style: theme.textTheme.bodyMedium?.copyWith(color: paused ? scheme.onSurface : scheme.onErrorContainer)),
        ),
      const SizedBox(height: 16),
      stop,
      const SizedBox(height: 8),
      Row(children: [Expanded(child: pause), const SizedBox(width: 8), Expanded(child: mark)]),
      const SizedBox(height: 10),
      Text('Tell the room you are recording. California requires everyone\'s consent.',
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
    ]);
  }

  Widget _liveText(BuildContext context) {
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

  @override
  Widget build(BuildContext context) {
    final r = recorder;
    void bookmark() {
      final folder = r.folder;
      if (folder == null || !r.busy) return;
      captureLiveBookmark(context, folder, r.seconds, canEdit: () => r.busy && r.folder == folder);
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): bookmark,
        const SingleActivator(LogicalKeyboardKey.keyB, meta: true): bookmark,
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(builder: (context, size) {
          // Side by side where there is room, so the live text gets the height (an iPad on its side).
          if (size.maxWidth >= 640) {
            return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SizedBox(
                width: 320,
                child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 20), child: _controls(context, bookmark, side: true)),
              ),
              const VerticalDivider(width: 1),
              Expanded(child: Padding(padding: const EdgeInsets.fromLTRB(24, 20, 24, 12), child: _liveText(context))),
            ]);
          }
          final controls = Padding(padding: const EdgeInsets.fromLTRB(20, 16, 20, 8), child: _controls(context, bookmark, side: false));
          // Large text or a short window: scroll, so Stop can always be reached.
          return SingleChildScrollView(
            child: Column(children: [
              controls,
              const Divider(height: 16),
              SizedBox(
                height: (size.maxHeight - 330).clamp(220.0, double.infinity),
                child: Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 8), child: _liveText(context)),
              ),
            ]),
          );
        }),
      ),
    );
  }
}

class LevelMeter extends StatelessWidget {
  const LevelMeter({super.key, required this.level});
  final double level;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        height: 12,
        child: LinearProgressIndicator(
          value: level,
          color: level > 0.9 ? Colors.orange : Colors.green,
          backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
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
          Text(verdict == null ? 'Talk normally for 5 seconds…' : 'Playing it back.'),
          const SizedBox(height: 12),
          LevelMeter(level: level),
          if (verdict != null) ...[
            const SizedBox(height: 12),
            Text(verdict!, style: TextStyle(color: ok ? Colors.green.shade700 : Theme.of(context).colorScheme.error)),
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
