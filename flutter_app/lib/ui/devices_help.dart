// "Using several devices": what moves between a phone, a tablet and a computer, how, and what can be
// out of date. Opened from the menu and from Voices…. Keep it in step with voice_export.dart and
// the voice library's file layout (voices.dart).
import 'package:material_ui/material_ui.dart';
import '../sync/google_auth.dart' show GoogleAuth;
import 'paths.dart' show onMobile;

class DevicesHelp extends StatelessWidget {
  const DevicesHelp({super.key});

  static Future<void> show(BuildContext context) => showDialog(context: context, builder: (_) => const DevicesHelp());

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Widget h(String s) => Padding(padding: const EdgeInsets.only(top: 14, bottom: 4), child: Text(s, style: t.titleSmall));
    Widget para(String s) => Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(s, style: t.bodyMedium));
    return AlertDialog(
      title: const Text('Using several devices'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            para('Each device keeps its own meetings. Your voices and the Names list can be the same on all of them.'),
            h('The same voices on every device'),
            para('Open Voices… on each device and sign in to the same Google Drive or OneDrive. '
                'After that, people you name or forget reach the other devices by themselves.'),
            para('No cloud account? Press Export… in Voices, send the file to the other device, and press Import… there.'),
            h('Two devices in the same meeting'),
            para('Record on both, for example one at each end of the table. Afterwards, share one recording to the other device. '
                'Open the meeting there and choose Add second recording.'),
            para('The app takes each part from the device that heard it better. This also helps it tell people apart.'),
            h('Moving a meeting'),
            if (GoogleAuth.available) para('To have all meetings on every device, turn on Sync meetings on each one.'),
            para(onMobile
                ? 'Open the meeting and choose Share in its menu.'
                : 'Open the meeting and choose Open folder in its menu. Everything about the meeting is in that folder.'),
            ExpansionTile(
              title: const Text('How this works'),
              tilePadding: EdgeInsets.zero,
              shape: const Border(),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                para('The app keeps a few numbers for each voice, never the sound.'),
                para('Voices sync when the app opens, soon after a change, and every 10 minutes while it is open. '
                    'They are in the app\'s own folder in your cloud storage. The app sees nothing else there.'),
                para('If two devices change the same person before they sync, the later change counts. '
                    'The Names list keeps the names from both.'),
                para('Import only adds. Without sync, forget a person on each device.'),
                if (!onMobile)
                  para('Computers can also share one folder that OneDrive or Google Drive syncs. '
                      'Choose it on each computer with Use another folder… in Voices. Keep it private: it holds other people\'s voices.'),
                para('Settings stay on each device. Each device downloads the speech models once.'),
              ],
            ),
          ]),
        ),
      ),
      actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
    );
  }
}
