// "Using several devices": what moves between a phone, a tablet and a computer, how, and what can be
// out of date. Opened from the menu and from Voices…. Keep it in step with voice_export.dart and
// the voice library's file layout (voices.dart).
import 'package:material_ui/material_ui.dart';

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
            para('Each device keeps its own meetings and its own copy of your voices. Nothing is uploaded '
                'unless you send it somewhere yourself.'),
            h('What moves, and what stays'),
            para('Your voices (the people you have named) and the Names list can move between devices. '
                'They are voice prints, a few numbers per person, never audio.'),
            para('Meetings stay on the device that recorded them. To move one, open it and use Share '
                '(phones and tablets) or Open folder (computers).'),
            para('Settings and the speech models stay on each device. Every device downloads the models once.'),
            h('Keep your voices in step: Google Drive or OneDrive'),
            para('Voices… > Sync > Google Drive or OneDrive, on every device, with the same account. From then on '
                'the voices sync by themselves: when the app opens, a few seconds after you name or forget someone, '
                'and every 10 minutes while it is open. They are kept in the app\'s own folder (Google Drive: "Meeting '
                'Recorder"; OneDrive: Apps > Local Meeting Recorder); the app can see nothing else there. Deleted '
                'voices go to the trash or recycle bin. Use the same service on all your devices.'),
            para('Forget, renaming a speaker and the Names list travel too. If two devices change the same thing '
                'before they sync, the later change wins, and the Names list keeps the names from both.'),
            h('Without cloud storage'),
            para('Voices… > Export… on the device that knows the voices, then Voices… > Import… on the other. '
                'Send the file any way you like: e-mail, Google Drive, OneDrive, AirDrop, a USB stick.'),
            para('On computers you can instead keep the voice library in a folder that OneDrive or Google Drive '
                'syncs (Voices… > Use another folder…), and point every computer at the same folder.'),
            h('What can be out of date'),
            para('With Google Drive, another device catches up the next time it syncs; a device that has been off '
                'or offline shows the voices it had until then.'),
            para('An imported copy is a snapshot. A voice you name later on the laptop reaches the phone only '
                'with the next Export and Import (or by itself in a synced folder).'),
            para('Import only adds. Forgetting a person on one device does not remove them from the others; '
                'forget them there too.'),
            para('If two devices learned from the same meeting, Import keeps the copy already on the device.'),
            para('In a synced folder, editing the Names list on two devices at the same moment can leave two '
                'copies of it; the newest one counts.'),
            h('Two devices in the same meeting'),
            para('Record on both: for example the laptop at one end of the table and a phone at the other. '
                'Afterwards share the phone\'s recording to the laptop, open the laptop\'s meeting and use '
                'Add second recording. The app lines the two up by sound and uses whichever heard each part better, '
                'which also helps tell people apart.'),
            para('Each device can record on its own at the same time without getting in the other\'s way.'),
          ]),
        ),
      ),
      actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
    );
  }
}
