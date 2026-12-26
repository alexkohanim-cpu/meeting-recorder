import 'package:material_ui/material_ui.dart';
import '../engine/library.dart' show clock;
import '../record/recorder.dart';

const recordRed = Color(0xFFC62828);

/// What the recorder is doing, in one word and one colour, the same everywhere it is shown.
(String, Color) recordingState(BuildContext context, Recorder r) => r.interrupted
    ? ('Waiting for the microphone', Theme.of(context).colorScheme.error)
    : r.state == RecState.paused
        ? ('Paused', Theme.of(context).colorScheme.onSurfaceVariant)
        : ('Recording', recordRed);

/// The recording in one line: state, time and Stop. Tapping it goes to the recording.
class RecordingStrip extends StatelessWidget {
  const RecordingStrip({super.key, required this.recorder, required this.onOpen, required this.onStop});
  final Recorder recorder;
  final VoidCallback onOpen, onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), r = recorder;
    final (label, color) = recordingState(context, r);
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
          child: Row(children: [
            Icon(r.state == RecState.paused || r.interrupted ? Icons.pause : Icons.fiber_manual_record, size: 16, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Tooltip(
                message: 'Go to the recording',
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelMedium),
                  ValueListenableBuilder<int>(
                    valueListenable: r.elapsed,
                    builder: (_, s, _) => Text(clock(s.toDouble()),
                        style: theme.textTheme.titleMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                  ),
                ]),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: recordRed, foregroundColor: Colors.white),
              icon: const Icon(Icons.stop),
              label: const Text('Stop'),
              onPressed: onStop,
            ),
          ]),
        ),
      ),
    );
  }
}

/// Above the list of meetings: one big Record button, and under it what a recording uses.
class RecordBar extends StatelessWidget {
  const RecordBar({
    super.key,
    required this.recorder,
    required this.menu,
    required this.onRecord,
    required this.onOpenRecording,
    required this.onChooseMic,
    required this.onTestMic,
    required this.people,
    required this.onPeople,
    this.online,
    this.onOnline,
  });
  final Recorder recorder;
  final Widget menu;
  final VoidCallback onRecord, onOpenRecording, onTestMic;
  final ValueChanged<String?> onChooseMic;
  final int people;
  final ValueChanged<int> onPeople;
  final bool? online; // null where a computer's own sound cannot be recorded
  final ValueChanged<bool>? onOnline;

  @override
  Widget build(BuildContext context) {
    final r = recorder, theme = Theme.of(context);
    final large = MediaQuery.textScalerOf(context).scale(10) > 13; // large text: one thing per line
    final call = online == null
        ? null
        : Tooltip(
            message: 'Turn on for Teams, Zoom or Meet so the other side is recorded too. Headphones avoid an echo.',
            child: FilterChip(
              label: const Text('Online call'),
              selected: online!,
              onSelected: r.busy ? null : onOnline,
            ),
          );
    Widget plain(Widget dropdown) => DropdownButtonHideUnderline(child: dropdown);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(children: [
        Row(children: [
          Expanded(
            child: r.busy
                ? RecordingStrip(recorder: r, onOpen: onOpenRecording, onStop: onRecord)
                : FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: recordRed,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(52),
                      textStyle: theme.textTheme.titleMedium,
                    ),
                    icon: const Icon(Icons.fiber_manual_record),
                    label: const Text('Record'),
                    onPressed: onRecord,
                  ),
          ),
          const SizedBox(width: 4),
          menu,
        ]),
        const SizedBox(height: 4),
        Row(children: [
          Icon(Icons.mic_none, size: 20, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: plain(DropdownButton<String>(
              isExpanded: true,
              value: r.offers(r.chosen) ? r.chosen! : '',
              items: [
                DropdownMenuItem(value: '', child: Text('Auto (${r.auto?.label ?? 'no microphone'})', overflow: TextOverflow.ellipsis)),
                for (final m in r.listedMics) DropdownMenuItem(value: m.id, child: Text(m.label, overflow: TextOverflow.ellipsis)),
                for (final hs in r.headsetChoices)
                  DropdownMenuItem(
                      value: hs.id,
                      child: Tooltip(
                          message: "Turns on the headset's microphone while it records. The headphones sound like a phone call until it stops.",
                          child: Text(hs.label, overflow: TextOverflow.ellipsis))),
              ],
              onChanged: (v) => onChooseMic(v == null || v.isEmpty ? null : v),
            )),
          ),
          MergeSemantics(
            child: Tooltip(
              message: 'Records 5 seconds and plays them back',
              child: TextButton(onPressed: r.busy ? null : onTestMic, child: const Text('Test mic')),
            ),
          ),
        ]),
        Row(children: [
          Icon(Icons.people_outline, size: 20, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Tooltip(
              message: 'Leave on Auto. If a meeting shows the wrong number of speakers, set the real number and redo the speakers.',
              child: plain(DropdownButton<int>(
                isExpanded: true,
                value: people,
                items: [
                  const DropdownMenuItem(value: 0, child: Text('Speakers: Auto', overflow: TextOverflow.ellipsis)),
                  for (var n = 1; n <= 15; n++) DropdownMenuItem(value: n, child: Text('$n ${n == 1 ? 'speaker' : 'speakers'}')),
                ],
                onChanged: (v) => onPeople(v ?? 0),
              )),
            ),
          ),
          if (call != null && !large) call,
        ]),
        if (call != null && large) Align(alignment: Alignment.centerLeft, child: call),
      ]),
    );
  }
}
