// Who uses the app on this device: their follow-ups say "You" and come first. The name is one more line
// in the settings file. Nothing sends it anywhere, and copied text always has the name instead of "You".
import 'package:material_ui/material_ui.dart';

import '../engine/meeting_notes.dart' show distinctNames, nameKey;

class You extends ChangeNotifier {
  static You instance = You(); // replaced in tests

  String? _name;
  bool _ask = true;
  void Function(String? name, bool ask)? _save;

  /// The name their voice has in the meetings; null while nobody said.
  String? get name => _name;

  /// Ask for it on the Follow-ups page, until someone answers or does not want to be asked.
  bool get ask => _ask && _name == null;

  void load({String? name, bool ask = true, void Function(String? name, bool ask)? save}) {
    _name = distinctNames([?name]).firstOrNull;
    _ask = ask;
    _save = save;
    notifyListeners();
  }

  /// Blank or null for nobody; then [ask] says whether the page may ask again.
  void set(String? name, {bool ask = false}) {
    _name = distinctNames([?name]).firstOrNull;
    _ask = ask;
    _save?.call(_name, _ask);
    notifyListeners();
  }

  /// The screen says "You", so people type that for themselves.
  static bool isSelf(String typed) => const {'you', 'me', 'myself', 'i'}.contains(nameKey(typed));

  /// An owner as someone [typed] it. Anyone they send the list to needs the name.
  String owner(String typed) => isSelf(typed) ? _name ?? typed : typed;
}

/// Asks for the name; [names] are the ones to pick from. Null when cancelled, empty to take it away.
Future<String?> askYourName(BuildContext context, List<String> names) =>
    showDialog<String>(context: context, builder: (_) => _YourName(names));

class _YourName extends StatefulWidget {
  const _YourName(this.names);
  final List<String> names;

  @override
  State<_YourName> createState() => _YourNameState();
}

class _YourNameState extends State<_YourName> {
  final _known = You.instance.name;
  late final _name = TextEditingController(text: _known);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _name,
    builder: (context, _) {
      final typed = _name.text.trim();
      final save = typed.isEmpty && _known == null ? null : () => Navigator.pop(context, typed);
      return AlertDialog(
        scrollable: true,
        title: const Text('Your name'),
        content: SizedBox(
          width: 440,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Use the name you have in your meetings. Your follow-ups then say “You” and come first. '
                'Your name stays on this device.',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _name,
                textInputAction: TextInputAction.done,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name'),
                onSubmitted: (_) => save?.call(),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final name in widget.names.take(12))
                    ChoiceChip(
                      label: Text(name),
                      selected: nameKey(typed) == nameKey(name),
                      onSelected: (on) => _name.text = on ? name : '',
                    ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: save, child: Text(typed.isEmpty && save != null ? 'Remove my name' : 'Save')),
        ],
      );
    },
  );
}

/// The question on the Follow-ups page, asked once: who of [names] is it?
class WhoIsYou extends StatelessWidget {
  const WhoIsYou({
    super.key,
    required this.names,
    required this.clear,
    required this.onName,
    required this.onOther,
    required this.onNever,
  });

  /// Whoever is in the most meetings first.
  final List<String> names;

  /// The first one is in clearly more meetings than anyone else.
  final bool clear;
  final ValueChanged<String> onName;
  final VoidCallback onOther, onNever;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    return Material(
      color: scheme.secondaryContainer,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 4, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      clear ? 'Are you ${names.first}?' : 'Which one is you?',
                      style: theme.textTheme.titleMedium?.copyWith(color: scheme.onSecondaryContainer),
                    ),
                  ),
                ),
                IconButton(
                  onPressed: onNever,
                  icon: const Icon(Icons.close),
                  color: scheme.onSecondaryContainer,
                  tooltip: 'Don’t ask again',
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Text(
                'Your follow-ups then say “You” and come first.',
                style: TextStyle(color: scheme.onSecondaryContainer),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (clear) ...[
                  FilledButton(onPressed: () => onName(names.first), child: const Text('Yes')),
                  TextButton(onPressed: onOther, child: const Text('Someone else…')),
                ] else ...[
                  for (final name in names.take(5)) ActionChip(label: Text(name), onPressed: () => onName(name)),
                  ActionChip(label: const Text('Someone else…'), onPressed: onOther),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
