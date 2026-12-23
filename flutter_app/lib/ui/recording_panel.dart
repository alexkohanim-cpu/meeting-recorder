import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../engine/library.dart';
import '../engine/preview.dart';
import '../record/player.dart';
import '../record/recorder.dart';
import '../engine/mics.dart';
import 'bookmarks.dart';

class RecordingPanel extends StatelessWidget {
  const RecordingPanel({super.key, required this.recorder, required this.onStop, this.lines = const [], this.note});
  final Recorder recorder;
  final VoidCallback onStop;
  final List<PreviewLine> lines;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final r = recorder, theme = Theme.of(context);
    void bookmark() {
      final folder = r.folder;
      if (folder == null || !r.busy) return;
      captureLiveBookmark(context, folder, r.seconds, canEdit: () => r.busy && r.folder == folder);
    }
    final controls = ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ValueListenableBuilder<int>(
              valueListenable: r.elapsed,
              builder: (_, seconds, _) => Text(clock(seconds.toDouble()),
                  style: theme.textTheme.displayLarge?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]))),
          const SizedBox(height: 16),
          ValueListenableBuilder<double>(
              valueListenable: r.meter,
              builder: (_, level, _) => LevelMeter(level: r.state == RecState.recording ? level : 0)),
          const SizedBox(height: 16),
          Text(r.note, textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 24),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            OutlinedButton.icon(
              icon: Icon(r.state == RecState.paused ? Icons.fiber_manual_record : Icons.pause),
              label: Text(r.state == RecState.paused ? 'Resume' : 'Pause'),
              onPressed: r.state == RecState.paused ? r.resume : r.pause,
            ),
            const SizedBox(width: 16),
            FilledButton.icon(icon: const Icon(Icons.stop), label: const Text('Stop and transcribe'), onPressed: onStop),
          ]),
          const SizedBox(height: 12),
          if (r.folder != null)
            Tooltip(
              message: 'Ctrl+B or ⌘B to bookmark',
              child: OutlinedButton.icon(
                icon: const Icon(Icons.bookmark_add_outlined),
                label: const Text('Bookmark this moment'),
                onPressed: bookmark,
              ),
            ),
          const SizedBox(height: 20),
          Text('Tell the room you are recording. California requires everyone\'s consent.',
              style: theme.textTheme.bodySmall, textAlign: TextAlign.center),
        ]),
      );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): bookmark,
        const SingleActivator(LogicalKeyboardKey.keyB, meta: true): bookmark,
      },
      child: Focus(autofocus: true, child: Padding(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 16),
      child: Column(children: [
        controls,
        const SizedBox(height: 16),
        if (note != null) Text(note!, style: theme.textTheme.bodySmall, textAlign: TextAlign.center),
        const Divider(height: 24),
        Expanded(
          child: ListView.builder(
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
      ]),
    )));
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
