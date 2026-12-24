import 'package:material_ui/material_ui.dart';

import '../engine/ollama_recap.dart' show modelLabel;
import 'summary_model.dart';

/// Summary settings: the quick summary, or a model already on this computer.
Future<void> showSummarySettings(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _SummarySettings());

class _SummarySettings extends StatefulWidget {
  const _SummarySettings();
  @override
  State<_SummarySettings> createState() => _SummarySettingsState();
}

class _SummarySettingsState extends State<_SummarySettings> {
  final settings = SummaryModel.instance;
  List<LocalModel>? models; // null while looking
  bool all = false;
  int older = 0;

  @override
  void initState() {
    super.initState();
    older = settings.olderCount();
    _look();
  }

  Future<void> _look() async {
    setState(() => models = null);
    final found = await settings.installed();
    if (mounted) setState(() => models = found);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) {
      final theme = Theme.of(context);
      final quiet = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
      final chosen = settings.chosen, found = models;
      // The one to try and the one in use; the others wait behind one button.
      final short = [
        for (final m in found ?? const <LocalModel>[])
          if (all || found!.length <= 4 || m.suggested || m.name == chosen) m,
      ];
      final hidden = (found?.length ?? 0) - short.length;
      final missing = chosen != null && found != null && !found.any((m) => m.name == chosen);
      return AlertDialog(
        title: const Text('Summary settings'),
        contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: RadioGroup<String?>(
              groupValue: chosen,
              onChanged: settings.choose,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const RadioListTile<String?>(
                    value: null,
                    title: Text('Quick summary'),
                    subtitle: Text('Ready right away, on any device.'),
                  ),
                  if (settings.possible) Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: Semantics(
                      header: true,
                      child: Text('Written by a model on this computer', style: theme.textTheme.titleSmall),
                    ),
                  ),
                  if (!settings.possible)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Text('Fuller summaries are written by a language model, and that needs a computer.', style: quiet),
                    )
                  else if (found == null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      child: Row(
                        children: [
                          const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                          const SizedBox(width: 12),
                          Expanded(child: Text('Looking for models…', style: quiet)),
                        ],
                      ),
                    )
                  else ...[
                    if (missing)
                      RadioListTile<String?>(
                        value: chosen,
                        title: Text(modelLabel(chosen)),
                        subtitle: Text('Not found right now. Start Ollama, or choose another.', style: TextStyle(color: theme.colorScheme.error)),
                      ),
                    for (final m in short)
                      RadioListTile<String?>(
                        value: m.name,
                        title: Text(m.label),
                        subtitle: Text(m.suggested ? '${m.size} · Suggested' : m.size),
                      ),
                    if (hidden > 0)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: TextButton(
                            onPressed: () => setState(() => all = true),
                            child: Text(hidden == 1 ? 'Show 1 more' : 'Show $hidden more'),
                          ),
                        ),
                      ),
                    if (found.isEmpty) ...[
                      if (!missing) Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(
                          'For fuller summaries, install Ollama from ollama.com and get a model such as gpt-oss:20b.',
                          style: quiet,
                        ),
                      ),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: TextButton(onPressed: _look, child: const Text('Look again')),
                        ),
                      ),
                    ] else ...[
                      SwitchListTile(
                        title: const Text('Write one after every transcript'),
                        subtitle: Text(
                          chosen == null
                              ? 'Choose a model first.'
                              : 'Also for recordings from your phone. A long meeting takes a few minutes. Turn this on on one computer only.',
                        ),
                        value: settings.automatic,
                        onChanged: chosen == null ? null : (on) => settings.choose(chosen, automatic: on),
                      ),
                      if (settings.automatic && older > 0)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Wrap(
                            spacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                older == 1 ? '1 meeting of the last two months has no real summary yet.' : '$older meetings of the last two months have no real summary yet.',
                                style: quiet,
                              ),
                              TextButton(
                                onPressed: () {
                                  settings.writeOlder();
                                  setState(() => older = 0);
                                },
                                child: Text(older == 1 ? 'Write it' : 'Write them'),
                              ),
                            ],
                          ),
                        ),
                    ],
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Text('The model runs on this computer. Your meeting is not sent anywhere for it.', style: quiet),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
      );
    },
  );
}
