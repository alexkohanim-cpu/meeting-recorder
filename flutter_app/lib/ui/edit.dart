// Editing a transcript as the desktop app does (app.rename_speaker, move_words, speaker_picker,
// rename_popup, show_voices): the same changes to transcript.json, then transcript.md is rewritten.
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import '../engine/library.dart';
import '../engine/naming.dart';
import '../engine/plain_error.dart';
import 'package:path/path.dart' as pth;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../engine/voice_export.dart';
import '../engine/voices.dart' as voices;
import '../sync/voice_sync.dart';
import 'devices_help.dart';
import 'paths.dart' show onMobile;
import 'meeting_view.dart' show speakerColor;

/// app.rename_speaker: a typed or confirmed name is yours now (no longer a suggestion).
String? renameSpeaker(String folder, int spk, String name) {
  try {
    final data = readTranscript(folder);
    final names = (data['names'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    if (name.isNotEmpty) {
      names['$spk'] = name;
    } else {
      names.remove('$spk');
    }
    data['names'] = names;
    ((data['guessed'] ??= <String, dynamic>{}) as Map).remove('$spk');
    (data['automaticNames'] as Map?)?.remove('$spk');
    ((data['introduced'] ??= <String, dynamic>{}) as Map).remove('$spk');
    writeTranscript(folder, data);
    render(folder);
    return null;
  } catch (e) {
    return plainError('The name was not saved.', e);
  }
}

/// app.move_words: give words first..last to a speaker already in the meeting, or to a new name.
String? moveWords(String folder, int first, int last, {int? spk, String? name}) {
  try {
    final data = readTranscript(folder);
    reassign(data, first, last, spk: spk, name: name);
    writeTranscript(folder, data);
    render(folder);
    return null;
  } catch (e) {
    return plainError('The speaker was not changed.', e);
  }
}

/// Names the library knows and colleagues' names (app.name_completer): the same spelling every
/// time keeps one person one person.
List<String> knownNames() {
  final all = <String>{};
  try {
    all.addAll(voices.names());
  } catch (_) {}
  try {
    all.addAll(voices.staffNames());
  } catch (_) {}
  return all.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

class NameField extends StatelessWidget {
  const NameField({super.key, required this.controller, required this.hint, required this.onSubmit, this.focus});
  final TextEditingController controller;
  final String hint;
  final VoidCallback onSubmit;
  final FocusNode? focus;

  @override
  Widget build(BuildContext context) {
    final names = knownNames();
    return RawAutocomplete<String>(
      textEditingController: controller,
      focusNode: focus ?? FocusNode(),
      optionsBuilder: (v) {
        final q = v.text.trim().toLowerCase();
        if (q.isEmpty) return const [];
        return names.where((n) => n.toLowerCase().contains(q)).take(8);
      },
      fieldViewBuilder: (context, c, f, submit) => TextField(
        controller: c,
        focusNode: f,
        autofocus: true,
        decoration: InputDecoration(hintText: hint, isDense: true, border: const OutlineInputBorder()),
        onSubmitted: (_) => onSubmit(),
      ),
      optionsViewBuilder: (context, select, options) => Align(
        alignment: Alignment.topLeft,
        child: Material(
          elevation: 4,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 280, maxHeight: 240),
            child: ListView(shrinkWrap: true, children: [
              for (final o in options) ListTile(dense: true, title: Text(o), onTap: () => select(o)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A speaker's longest passages, longest first: (passage index, start, seconds, opening words).
List<(int, double, double, String)> longestPassages(Meeting m, int spk, {int count = 3}) {
  final out = <(int, double, double, String)>[];
  for (var i = 0; i < m.turns.length; i++) {
    final t = m.turns[i];
    if ((t['spk'] as num).toInt() != spk) continue;
    final start = (t['start'] as num).toDouble(), end = (t['end'] as num).toDouble();
    final words = (t['text'] as String).split(' ');
    out.add((i, start, end - start, words.take(14).join(' ') + (words.length > 14 ? '…' : '')));
  }
  out.sort((a, b) => b.$3.compareTo(a.$3));
  return out.take(count).toList();
}

/// app.rename_popup: rename a speaker, or Confirm the library's suggestion. [play] plays one of
/// the speaker's longest passages (and shows it in the transcript), the easiest way to tell who it is.
Future<String?> askSpeakerName(BuildContext context, Meeting m, int spk, {void Function(int passage, double start)? play}) {
  final current = m.names['$spk'] ?? '';
  final automatic = m.automatic.contains('$spk');
  final guessed = m.guessed.containsKey('$spk');
  final c = TextEditingController(text: current);
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      final confirming = guessed && c.text.trim() == current;
      void done() => Navigator.pop(ctx, c.text.trim());
      c.addListener(() => set(() {}));
      return AlertDialog(
        title: Text(automatic ? 'Edit speaker name' : guessed ? 'Is this $current?' : 'Who is ${m.nameOf(spk)}?'),
        content: SizedBox(
          width: 340,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            NameField(controller: c, hint: 'Type a name', onSubmit: done),
            if (play != null) ...[
              const SizedBox(height: 12),
              Text('Their longest passages: listen to tell who it is.', style: Theme.of(ctx).textTheme.labelMedium),
              for (final (i, start, secs, words) in longestPassages(m, spk))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: IconButton(icon: const Icon(Icons.play_circle_outline), tooltip: 'Play from ${clock(start)}', onPressed: () => play(i, start)),
                  title: Text('${secs.round()} s at ${clock(start)}'),
                  subtitle: Text(words, maxLines: 2, overflow: TextOverflow.ellipsis),
                  onTap: () => play(i, start),
                ),
            ],
            const SizedBox(height: 8),
            Text(
              automatic
                  ? 'The app knows this voice from earlier meetings. Type another name if it is wrong.'
                  : guessed
                  ? 'The app thinks it knows this voice. Press Confirm if it is right, or type another name.'
                  : 'The app remembers this voice for later meetings. If one person shows up as two voices, give both the same name.',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: done, child: Text(confirming ? (automatic ? 'Teach voice' : 'Confirm') : 'Save')),
        ],
      );
    }),
  );
}

/// app.speaker_picker: who said these words? Same as before / after first, then everyone else,
/// then a new name. Returns (speaker) or (name), or null when cancelled.
Future<(int?, String?)?> pickSpeaker(BuildContext context, Meeting m, List words, int first, int last, String what) {
  final order = m.speakerOrder;
  final now = {for (var i = first; i <= last; i++) (words[i]['spk'] as num).toInt()};
  final near = <(int, String)>[];
  for (final (where, j) in [('Same as before', first - 1), ('Same as after', last + 1)]) {
    if (j >= 0 && j < words.length) {
      final s = (words[j]['spk'] as num).toInt();
      if (!(now.length == 1 && now.contains(s)) && !near.any((n) => n.$1 == s)) near.add((s, where));
    }
  }
  final c = TextEditingController();
  Widget dot(int s) => CircleAvatar(radius: 6, backgroundColor: speakerColor(context, order.indexOf(s).clamp(0, 99)));
  return showDialog<(int?, String?)>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Who said $what?'),
      content: SizedBox(
        width: 360,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final (s, where) in near)
            ListTile(dense: true, leading: dot(s), title: Text('$where: ${m.nameOf(s)}'), onTap: () => Navigator.pop(ctx, (s, null))),
          if (near.isNotEmpty) const Divider(),
          for (final s in order)
            if (!(now.length == 1 && now.contains(s)) && !near.any((n) => n.$1 == s))
              ListTile(dense: true, leading: dot(s), title: Text(m.nameOf(s)), onTap: () => Navigator.pop(ctx, (s, null))),
          const SizedBox(height: 8),
          NameField(
            controller: c,
            hint: 'Someone else…',
            onSubmit: () {
              if (c.text.trim().isNotEmpty) Navigator.pop(ctx, (null, c.text.trim()));
            },
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            if (c.text.trim().isNotEmpty) Navigator.pop(ctx, (null, c.text.trim()));
          },
          child: const Text('Move'),
        ),
      ],
    ),
  );
}

/// app.show_voices: everyone the library knows, how much taught it, Forget, Use another folder.
class VoicesDialog extends StatefulWidget {
  const VoicesDialog({super.key});
  @override
  State<VoicesDialog> createState() => _VoicesDialogState();
}

class _VoicesDialogState extends State<VoicesDialog> {
  String? message;

  /// The whole library as one small zip: phones and the iPad hand it to the share sheet (e-mail,
  /// Drive, AirDrop), computers save it where you choose.
  Future<void> export() async {
    final (zip, people) = exportLibrary();
    final stamp = DateTime.now().toIso8601String().substring(0, 10);
    final name = 'voice-library-$stamp.zip';
    try {
      if (onMobile) {
        final file = File(pth.join((await getTemporaryDirectory()).path, name))..writeAsBytesSync(zip);
        await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: 'application/zip')], subject: name));
        setState(() => message = 'Shared $people voice${people == 1 ? '' : 's'}. Import the file on the other device.');
      } else {
        final where = await FilePicker.saveFile(
            dialogTitle: 'Save the voice library', fileName: name, bytes: zip, mimeType: 'application/zip');
        if (where == null) return;
        setState(() => message = 'Saved $people voice${people == 1 ? '' : 's'} as $name. Import it on the other device.');
      }
    } catch (e) {
      setState(() => message = plainError('The voices were not exported.', e));
    }
  }

  /// A library exported elsewhere, merged in: new people and meetings are added, nothing here is
  /// replaced, and the Names list gets the names it lacked.
  Future<void> import() async {
    final picked = await FilePicker.pickFiles(
        dialogTitle: 'Choose an exported voice library', type: FileType.custom, allowedExtensions: ['zip']);
    final path = picked.where((f) => f.path != null).firstOrNull?.path;
    if (path == null) return;
    try {
      final r = importLibrary(File(path).readAsBytesSync());
      VoiceSync.instance.soon();
      setState(() => message = r.people + r.added + r.names == 0
          ? 'Nothing new: this device already has every voice in that file.'
          : 'Added ${r.people} new ${r.people == 1 ? 'person' : 'people'}, ${r.added} more meeting'
              '${r.added == 1 ? '' : 's'} of voice${r.names > 0 ? ' and ${r.names} name${r.names == 1 ? '' : 's'}' : ''}.'
              '${r.kept > 0 ? ' ${r.kept} already here were kept as they are.' : ''}');
    } on FormatException {
      setState(() => message = 'There are no voices in that file. Choose the .zip file that Export made on the other device.');
    } catch (e) {
      setState(() => message = plainError('The voices were not imported.', e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final folks = voices.people().values.toList()..sort((a, b) => b.seconds.compareTo(a.seconds));
    final where = voices.libraryDir();
    return AlertDialog(
      title: const Text('Voices'),
      content: SizedBox(
        width: 460,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Flexible(child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            folks.isEmpty
                ? 'No voices yet. Name a speaker in a meeting and the app learns that voice.'
                : 'Names you typed or confirmed, learned as voice prints (never audio).',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .4),
            child: ListView(shrinkWrap: true, children: [
              for (final p in folks)
                ListTile(
                  dense: true,
                  title: Text(p.name),
                  subtitle: Text('${p.samples.length} meeting${p.samples.length == 1 ? '' : 's'}, ${clock(p.seconds.toDouble())} of speech'),
                  trailing: TextButton(
                    child: const Text('Forget'),
                    onPressed: () async {
                      final yes = await showDialog<bool>(
                        context: context,
                        builder: (c) => AlertDialog(
                          title: Text('Forget ${p.name}?'),
                          content: const Text('Their voice prints are deleted. Names already in meetings stay.'),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Forget')),
                          ],
                        ),
                      );
                      if (yes == true) {
                        setState(() => voices.forget(p.name));
                        VoiceSync.instance.soon();
                      }
                    },
                  ),
                ),
            ]),
          ),
          const Divider(),
          if (VoiceSync.instance.available) const _DriveSync(),
          SelectableText('Folder: $where', style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 4),
          Text('Put it in OneDrive or a synced folder and point the app on your other devices at the same folder: '
              'each device writes its own files, so syncing never conflicts. Keep it private: these are colleagues\' voices.',
              style: Theme.of(context).textTheme.bodySmall),
          ]))),
          if (message != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(message!)),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => DevicesHelp.show(context), child: const Text('Several devices?')),
        TextButton(onPressed: import, child: const Text('Import…')),
        TextButton(onPressed: folks.isEmpty ? null : export, child: const Text('Export…')),
        TextButton(
          child: const Text('Use another folder…'),
          onPressed: () async {
            final uri = await FilePicker.pickDirectory(dialogTitle: 'Folder for the voice library');
            if (uri == null) return;
            final dir = uri.isScheme('file') ? uri.toFilePath() : uri.path;
            try {
              final now = voices.setLibraryDir(dir);
              setState(() => message = 'The voice library is now in $now.');
            } catch (e) {
              setState(() => message = plainError('The voices stay where they were.', e, next: 'Choose another folder.'));
            }
          },
        ),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ],
    );
  }
}

/// Voices… > Sync: sign in once to Google Drive or OneDrive, and every device signed in to the same
/// account keeps the same voices (sync/voice_sync.dart).
class _DriveSync extends StatelessWidget {
  const _DriveSync();

  @override
  Widget build(BuildContext context) {
    final sync = VoiceSync.instance;
    final small = Theme.of(context).textTheme.bodySmall;
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        String status;
        final where = sync.provider?.label ?? 'cloud storage';
        if (!sync.signedIn) {
          status = 'Keep these voices in step on all your devices through your own Google Drive or OneDrive. '
              'The app sees only its own folder there.';
        } else if (sync.busy) {
          status = 'Syncing with $where (${sync.email ?? '?'})…';
        } else if (sync.last != null) {
          final mins = DateTime.now().difference(sync.last!).inMinutes;
          status = 'Synced with $where (${sync.email ?? '?'}) ${mins < 1 ? 'just now' : '$mins min ago'}.';
        } else {
          status = 'Signed in to $where as ${sync.email ?? '?'}.';
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: double.infinity,
              child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.cloud_sync_outlined, size: 18),
                  const SizedBox(width: 6),
                  Text(sync.signedIn ? where : 'Sync', style: Theme.of(context).textTheme.titleSmall),
                ]),
                Wrap(children: [
                  if (!sync.signedIn)
                    for (final c in sync.offered)
                      TextButton(onPressed: sync.busy ? null : () => sync.signIn(c), child: Text(c.label))
                  else ...[
                    TextButton(onPressed: sync.busy ? null : sync.syncNow, child: const Text('Sync now')),
                    TextButton(onPressed: sync.busy ? null : sync.signOut, child: const Text('Sign out')),
                  ],
                ]),
              ]),
            ),
            Text(status, style: small),
            if (sync.error != null)
              Text(sync.error!, style: small?.copyWith(color: Theme.of(context).colorScheme.error)),
          ]),
        );
      },
    );
  }
}

