import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as pth;
import 'package:url_launcher/url_launcher.dart';
import '../engine/naming.dart' show undoTidy;
import 'package:material_ui/material_ui.dart';
import '../engine/dates.dart';
import '../engine/combine.dart' show decodeSecond;
import '../engine/import.dart';
import '../engine/job.dart';
import '../engine/library.dart';
import '../engine/library_index.dart';
import '../engine/preview_text.dart';
import '../engine/meeting_notes.dart';
import '../engine/preview.dart';
import '../engine/recognizer.dart';
import '../record/player.dart';
import '../record/recorder.dart';
import 'meeting_view.dart';
import 'meeting_history.dart';
import 'background.dart';
import '../record/stay_running.dart';
import 'decoder.dart';
import 'edit.dart';
import 'paths.dart';
import 'recording_panel.dart';
import '../engine/model_download.dart';
import '../sync/voice_sync.dart';
import '../sync/google_auth.dart';
import '../sync/meeting_sync_controller.dart';
import 'meeting_sync_dialog.dart';
import 'devices_help.dart';
import 'names_dialog.dart';
import 'settings.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  LibraryIndex? library;
  bool _visible = true;
  bool _toggling = false; // Record or Stop is being handled: a second tap must not start another
  List<Recovered> recovered = []; // recordings cut short last time, until the notice is dismissed

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _visible = state != AppLifecycleState.paused && state != AppLifecycleState.hidden;
    final r = recorder;
    if (r?.busy ?? false) r!.trail?.add('app ${state.name}', seconds: r.seconds);
    if (state == AppLifecycleState.resumed) refresh();
    if (!onMobile) return;
    // Nobody reads the live text in the background, and its speech models are over 1 GB: enough for
    // iPadOS to choose this app when another one needs memory. The recording itself needs very little.
    _previewRest?.cancel();
    if (state == AppLifecycleState.paused && (r?.busy ?? false)) {
      _previewRest = Timer(const Duration(seconds: 10), () => _stopPreview('Live text rests while the app is in the background.'));
    } else if (state == AppLifecycleState.resumed && (r?.busy ?? false) && preview == null && !_previewOff) {
      _startPreview();
    }
  }

  @override
  void didHaveMemoryPressure() {
    final r = recorder;
    if (r == null || !r.busy) return;
    r.trail?.add('low memory', seconds: r.seconds);
    if (preview == null) return;
    _previewOff = true;
    _stopPreview('Live text is off to save memory. Everything is still being recorded.');
  }
  Paths? paths;
  Settings? settings;
  Recorder? recorder;
  MeetingSyncController? meetingSync;
  final player = Player();
  List<Meeting> meetings = [];

  /// Bumped on every change: a meeting opened as its own page (phones, narrow windows) listens to it,
  /// since a pushed page is not rebuilt by this screen's setState (it froze on Android: the timer,
  /// the level meter and progress only moved when the page was left).
  final _changed = ValueNotifier<int>(0);

  /// The window is wide enough for the list and a meeting side by side (else a meeting is a page).
  bool _wide = true;
  String? _pageOpen; // the meeting shown as its own page, if any
  ({String id, double seconds, int serial})? _sourcePassage;
  int _passageSerial = 0;

  void openPage(Meeting m) {
    if (_pageOpen != null) return;
    _pageOpen = m.id;
    Navigator.of(context)
        .push(MaterialPageRoute(
            builder: (_) => ValueListenableBuilder<int>(
                  valueListenable: _changed,
                  builder: (_, _, _) => Scaffold(
                    appBar: AppBar(),
                    body: detail(meetings.where((x) => x.id == _pageOpen).firstOrNull ?? m),
                  ),
                )))
        .whenComplete(() => _pageOpen = null);
  }

  void openMeetingReference(Meeting meeting, double? seconds) {
    if (!mounted || !meetings.any((item) => item.id == meeting.id)) return;
    if (seconds != null) {
      final latest = readMeeting(Directory(meeting.folder));
      if (latest == null || meetingNotesSourceDigest(latest) != meetingNotesSourceDigest(meeting)) {
        toast('The transcript has changed. Run the search again to find this passage.');
        refresh();
        return;
      }
    }
    setState(() {
      selected = meeting.id;
      if (_pageOpen != null) _pageOpen = meeting.id;
      _sourcePassage = seconds == null
          ? null
          : (id: meeting.id, seconds: seconds, serial: ++_passageSerial);
    });
    if (!_wide && _pageOpen == null) openPage(meeting);
  }

  /// Long-press on a meeting in the list: delete it without opening it.
  Future<void> deleteFromList(Meeting m) async {
    if (recorder?.folder == m.folder || jobs.containsKey(m.id)) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete "${m.title}"?'),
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
    if (yes != true || !mounted) return;
    final error = await trash(m.folder);
    if (!mounted) return;
    if (error != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
    if (selected == m.id) setState(() => selected = null);
    refresh();
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _changed.value++;
  }
  String? selected;
  String query = '';
  final search = FocusNode();
  final jobs = <String, Progress>{};
  final errors = <String, String>{};
  Timer? timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    () async {
      final p = await Paths.resolve();
      final s = await Settings.load();
      recovered = recoverUnfinished(p.notes);
      // One written to seconds ago was left alone (another window may be recording): look once more.
      _recoverLater = Timer(const Duration(seconds: 15), () {
        if (!mounted) return;
        final late = recoverUnfinished(p.notes, except: recorder?.folder);
        if (late.isEmpty) return;
        setState(() => recovered = [...recovered, ...late]);
        refresh();
      });
      final r = Recorder(chosen: s.get<String>('mic'), onBluetoothInUse: (m) => s.set('bt_restore', m.isEmpty ? null : m))
        ..addListener(() => setState(() {}));
      VoiceSync.instance.onChanged = refresh; // names from other devices show in the list
      unawaited(VoiceSync.instance.start());
      StayRunning.onStop = () {
        if (recorder?.busy ?? false) toggleRecord(); // stop, then the transcript starts
      };
      await r.restoreBluetooth(Map<String, dynamic>.from(s.get<Map>('bt_restore') ?? {}));
      s.set('bt_restore', null);
      await r.refreshMics();
      setState(() {
        paths = p;
        library = LibraryIndex(p.notes);
        settings = s;
        recorder = r;
        meetingSync = MeetingSyncController(p.notes, s, (folder) {
          final id = pth.basename(folder);
          return (r.busy && r.folder == folder) || jobs.containsKey(id);
        }, (folder) {
          final id = pth.basename(folder);
          return id == selected || id == _pageOpen;
        }, refresh, hold: () => r.busy);
      });
      unawaited(meetingSync!.start());
      refresh();
      timer = Timer.periodic(const Duration(seconds: 4), (_) {
        if (r.busy || !_visible) return; // the meeting being recorded comes first; Stop looks again
        refresh();
        r.refreshMics();
      });
    }();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _previewRest?.cancel();
    _recoverLater?.cancel();
    preview?.stop();
    _changed.dispose();
    timer?.cancel();
    meetingSync?.dispose();
    recorder?.dispose();
    player.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    final lib = library;
    if (lib == null) return;
    await lib.refresh();
    if (mounted && !identical(meetings, lib.meetings)) setState(() => meetings = lib.meetings);
  }

  Meeting? get current => meetings.where((m) => m.id == selected).firstOrNull;

  int get people => settings?.get<int>('people') ?? 0;
  int get threads => Platform.numberOfProcessors.clamp(2, 6);

  Future<void> meetingJob(Meeting m, JobKind kind, String first, {String? second}) async {
    final p = paths;
    if (p == null || jobs.containsKey(m.id)) return;
    setState(() {
      jobs[m.id] = Progress(first, 0);
      errors.remove(m.id);
    });
    final what = {JobKind.respeak: 'Redoing speakers', JobKind.combine: 'Adding the second recording'}[kind] ?? 'Transcribing';
    final stop = await BackgroundWork.begin(what, m.title);
    final error = await whileWorking(m.folder, kind == JobKind.respeak ? 'speakers' : 'transcribing',
        () => runJob(kind, m.folder, p.models, second: second, people: people, threads: threads, stop: stop?.future, onProgress: (pr) {
              BackgroundWork.progress(pr.fraction, pr.stage);
              if (mounted) setState(() => jobs[m.id] = pr);
            }));
    BackgroundWork.end(error == null, what, m.title);
    if (!mounted) return;
    if (error == null && kind == JobKind.transcribe) await _prepareMeetingNotes(m);
    if (!mounted) return;
    setState(() {
      jobs.remove(m.id);
      if (error != null) errors[m.id] = error;
    });
    refresh();
    meetingSync?.soon();
  }

  Future<void> _prepareMeetingNotes(Meeting meeting) async {
    try {
      final folder = Directory(meeting.folder);
      final transcript = readMeeting(folder);
      if (transcript == null || transcript.turns.isEmpty || readMeetingNotes(transcript) != null) return;
      final draft = await compute(generateMeetingNotes, transcript);
      final current = readMeeting(folder);
      if (!mounted || current == null || current.working != null ||
          draft.isStale(current) || readMeetingNotes(current) != null) {
        return;
      }
      saveMeetingNotes(current, draft);
    } on Exception {
      // A failed draft should leave the finished transcript ready to use.
      if (mounted) toast('The transcript is ready. Open Meeting notes to try generating a recap.');
    }
  }

  Future<void> transcribeMeeting(Meeting m) => meetingJob(m, JobKind.transcribe, 'Starting');
  Future<void> respeakMeeting(Meeting m) => meetingJob(m, JobKind.respeak, 'Telling speakers apart');

  /// "Add 2nd recording…" (engine.combine): another device's recording of the same meeting (a phone
  /// at the other end of the table, its .zip download too) rewrites the transcript from both.
  Future<void> addSecondRecording(Meeting m) async {
    if (jobs.containsKey(m.id)) return;
    final picked = await FilePicker.pickFiles(
        dialogTitle: 'The same meeting, recorded on another device', type: FileType.custom, allowedExtensions: importExtensions);
    final source = picked.where((f) => f.path != null).firstOrNull?.path;
    if (source == null || !mounted) return;
    setState(() {
      jobs[m.id] = Progress('Reading ${pth.basename(source)}', 0);
      errors.remove(m.id);
    });
    String raw;
    try {
      raw = await decodeSecond(m.folder, source, native: systemDecode);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        jobs.remove(m.id);
        errors[m.id] = e is StateError ? e.message : '$e';
      });
      return;
    }
    if (!mounted) return;
    setState(() => jobs.remove(m.id));
    await meetingJob(m, JobKind.combine, 'Lining up the second recording', second: '$raw\t${pth.basename(source)}');
  }

  /// After a name is typed, confirmed or a passage moved: teach the voice library (engine.learn).
  Future<void> learn(Meeting m) async {
    final p = paths;
    if (p == null) return;
    final learned = <String>[];
    await runJob(JobKind.learn, m.folder, p.models, threads: 2, onFound: learned.add);
    VoiceSync.instance.soon();
    if (mounted && learned.isNotEmpty) toast('The voice library learned ${learned.join(', ')}.');
  }

  LivePreview? preview;
  final liveText = PreviewText();
  String? previewNote;

  String? allJob; // Suggest names / Tidy short bits in all meetings / Reading an imported file
  double? allFraction; // null: no percentage (reading a file)

  Future<void> suggestAll() async {
    final p = paths;
    if (p == null || allJob != null) return;
    setState(() {
      allJob = 'Finding known voices';
      allFraction = 0;
    });
    final found = <String>[];
    final stop = await BackgroundWork.begin('Suggesting names', 'All meetings');
    final error = await runJob(JobKind.suggestAll, p.notes, p.models, threads: threads, stop: stop?.future, onProgress: (pr) {
      BackgroundWork.progress(pr.fraction, pr.stage);
      if (mounted) setState(() => allFraction = pr.fraction);
    }, onFound: found.add);
    BackgroundWork.end(error == null, 'Suggesting names', 'All meetings');
    if (!mounted) return;
    setState(() => allJob = null);
    refresh();
    meetingSync?.soon();
    final named = found.where((f) => !f.split('\t').last.startsWith('!')).length;
    toast(error ?? (named == 0 ? 'No new suggestions: every voice the library knows is already named.' : 'Suggested $named name${named == 1 ? '' : 's'}, marked "?". Confirm them in each meeting.'));
  }

  /// "Transcribe a file…" (app.pick_file): recordings from a phone (a Pixel Recorder .m4a or its .zip
  /// download), Otter, Teams, anything with sound. Each becomes a meeting, then they transcribe one
  /// after another.
  /// The speech models, downloaded once on a new computer (setup_models.py).
  String? modelError;
  Future<void> getModels() async {
    final p = paths;
    if (p == null || allJob != null) return;
    setState(() {
      allJob = 'Downloading speech models';
      allFraction = 0;
      modelError = null;
    });
    await StayRunning.hold('models', 'Downloading speech models');
    try {
      await downloadModels(p.models, progress: (stage, f) {
        if (mounted) {
          setState(() {
            allJob = stage;
            allFraction = f;
          });
        }
      });
    } catch (e) {
      modelError = 'The download did not finish: $e. Check the internet connection and press Download again; '
          'it continues where it stopped.';
    }
    await StayRunning.release('models');
    if (mounted) setState(() => allJob = null);
  }

  /// The app closed during a recording last time: say so, and that the sound is safe.
  Widget recoveredCard(BuildContext context) {
    final last = recovered.last;
    final m = meetings.where((x) => x.folder == last.folder).firstOrNull;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Your last recording was cut short', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          Text('The app closed while it was recording. The first ${clock(last.seconds)} is saved.',
              style: Theme.of(context).textTheme.bodySmall),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton(onPressed: () => setState(() => recovered = []), child: const Text('Dismiss')),
            if (m != null)
              FilledButton.tonal(
                onPressed: () {
                  setState(() => recovered = []);
                  openMeetingReference(m, null);
                },
                child: const Text('Open it'),
              ),
          ]),
        ]),
      ),
    );
  }

  Widget modelsCard(BuildContext context) => Card(
        margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('One more step: the speech models', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
                'Transcribing needs the speech and voice models (about 1.1 GB, downloaded once). After that '
                'everything runs on this device and nothing is uploaded. You can record meanwhile.',
                style: Theme.of(context).textTheme.bodySmall),
            if (modelError != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(modelError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            const SizedBox(height: 8),
            FilledButton.icon(icon: const Icon(Icons.download), label: const Text('Download models'), onPressed: getModels),
          ]),
        ),
      );

  Future<void> importFiles() async {
    final p = paths;
    if (p == null || allJob != null) return;
    final picked = await FilePicker.pickFiles(
        dialogTitle: 'Choose recordings', type: FileType.custom, allowedExtensions: importExtensions);
    final sources = [for (final f in picked) if (f.path != null) f.path!];
    if (sources.isEmpty || !mounted) return;
    final added = <String>[];
    final failed = <String>[];
    for (final source in sources) {
      setState(() {
        allJob = 'Reading ${pth.basename(source)}${sources.length > 1 ? ' (${added.length + failed.length + 1} of ${sources.length})' : ''}';
        allFraction = null;
      });
      try {
        added.add(await importRecording(source, p.notes, native: systemDecode));
      } catch (e) {
        failed.add('${pth.basename(source)}: ${e is StateError ? e.message : e}');
      }
      if (!mounted) return;
    }
    setState(() => allJob = null);
    await refresh();
    if (failed.isNotEmpty) toast('Could not read ${failed.join('; ')}');
    for (final folder in added) {
      final m = meetings.where((x) => x.folder == folder).firstOrNull;
      if (m == null || !mounted) continue;
      if (folder == added.first) setState(() => selected = m.id);
      await transcribeMeeting(m);
    }
  }

  Future<void> tidyAll() async {
    final p = paths;
    if (p == null || allJob != null) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Tidy short bits in all meetings?'),
        content: const Text('One- and two-word scraps in the middle of one person\'s talk go back to that person. '
            'Each meeting keeps its previous transcript, and you can Undo.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Tidy')),
        ],
      ),
    );
    if (yes != true) return;
    setState(() {
      allJob = 'Tidying short bits';
      allFraction = 0;
    });
    final moved = <String>[];
    final error = await runJob(JobKind.tidyAll, p.notes, p.models, onProgress: (pr) {
      if (mounted) setState(() => allFraction = pr.fraction);
    }, onFound: moved.add);
    if (!mounted) return;
    setState(() => allJob = null);
    refresh();
    final folders = [for (final f in moved) f.split('\t').first];
    final count = moved.fold<int>(0, (n, f) => n + (int.tryParse(f.split('\t').last) ?? 0));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 20),
      content: Text(error ?? 'Gave $count short bits back in ${folders.length} meetings.'),
      action: folders.isEmpty
          ? null
          : SnackBarAction(
              label: 'Undo',
              onPressed: () {
                for (final f in folders) {
                  undoTidy(f);
                }
                refresh();
              }),
    ));
  }

  Widget menu(BuildContext context) => PopupMenuButton<String>(
        tooltip: 'More',
        onSelected: (v) async {
          switch (v) {
            case 'import':
              importFiles();
            case 'reference':
              await showLibraryReference(context, meetings: meetings, openPassage: openMeetingReference);
            case 'suggest':
              suggestAll();
            case 'tidy':
              tidyAll();
            case 'voices':
              await showDialog(context: context, builder: (_) => const VoicesDialog());
              refresh();
            case 'meeting-sync':
              final sync = meetingSync;
              if (sync != null) await showMeetingSync(context, sync);
            case 'names':
              await showDialog(context: context, builder: (_) => const NamesDialog());
            case 'devices':
              await DevicesHelp.show(context);
            case 'notes':
              if (paths != null) launchUrl(Uri.file(paths!.notes));
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'import', child: Text('Transcribe a file…')),
          if (meetings.any((m) => m.turns.isNotEmpty))
            const PopupMenuItem(value: 'reference', child: Text('Ask your meeting library…')),
          const PopupMenuItem(value: 'suggest', child: Text('Suggest names in all meetings')),
          const PopupMenuItem(value: 'tidy', child: Text('Tidy short bits in all meetings')),
          const PopupMenuItem(value: 'voices', child: Text('Voices…')),
          if (GoogleAuth.available && meetingSync != null)
            const PopupMenuItem(value: 'meeting-sync', child: Text('Sync meetings…')),
          const PopupMenuItem(value: 'names', child: Text('Names list…')),
          const PopupMenuItem(value: 'devices', child: Text('Using several devices')),
          if (!onMobile) const PopupMenuItem(value: 'notes', child: Text('Open notes folder')),
        ],
      );

  Future<void> toggleRecord() async {
    if (_toggling) return;
    _toggling = true;
    Future<void> Function()? then;
    try {
      then = await (recorder?.busy ?? false ? _stopRecording() : _startRecording());
    } finally {
      _toggling = false; // the button works again; what follows may take a while
    }
    await then?.call();
  }

  /// Returns what is left to do once the recording is safe and the next one may start.
  Future<Future<void> Function()?> _stopRecording() async {
    final r = recorder!;
    final live = _detachPreview();
    final folder = await r.stop();
    return () async {
      await refresh();
      if (!mounted) return;
      final m = meetings.where((x) => x.folder == folder).firstOrNull;
      if (m != null && !r.busy) setState(() => selected = m.id);
      await live; // the live text's speech models leave memory before the transcript loads them again
      if (m != null && mounted) unawaited(transcribeMeeting(m));
    };
  }

  Future<Future<void> Function()?> _startRecording() async {
    final r = recorder, p = paths;
    if (r == null || p == null) return null;
    await player.unload();
    final error = await r.start(p.notes, online: !onMobile && (settings?.get<bool>('online') ?? false));
    if (error != null) {
      toast(error);
      return null;
    }
    final folder = r.folder;
    liveText.clear();
    _previewOff = false;
    return () async {
      await refresh();
      if (!mounted || r.folder != folder) return; // stopped again already
      setState(() {
        selected = meetings.where((x) => x.folder == folder).firstOrNull?.id ?? selected;
        if (!_wide) {
          // a phone: show the recording (timer, meter, live text) instead of leaving the list up
          final m = meetings.where((x) => x.folder == folder).firstOrNull;
          if (m != null) WidgetsBinding.instance.addPostFrameCallback((_) => openPage(m));
        }
      });
      await _startPreview();
    };
  }

  Timer? _previewRest, _recoverLater;
  bool _previewOff = false; // memory ran low: no live text for the rest of this recording
  bool _previewStarting = false;
  bool _previewWanted = false; // cleared by Stop or a rest, also while the models are still loading
  Future<void> _previewFreed = Future.value(); // the last preview's models are out of memory

  Future<void> _startPreview() async {
    final r = recorder, p = paths;
    if (r == null || p == null || !r.busy) return;
    _previewWanted = true;
    if (preview != null || _previewStarting) return; // one that is starting looks at _previewWanted
    _previewStarting = true;
    try {
      while (mounted && _previewWanted && r.busy) {
        final folder = r.folder;
        setState(() => previewNote = 'Starting the live preview…');
        await _previewFreed; // never two sets of models at once
        final live = await LivePreview.start(p.models, (line) {
          if (mounted && r.folder == folder) setState(() => liveText.add(line));
        });
        if (!mounted || !_previewWanted || !r.busy || r.folder != folder) {
          await (_previewFreed = live?.stop() ?? Future.value());
          continue; // perhaps the next recording wants one
        }
        if (live != null) {
          preview = live;
          r.onAudio = live.add;
        }
        setState(() => previewNote = live == null
            ? 'No live preview: the speech models are not on this device yet.'
            : 'Rough live preview. A name appears when a voice clearly matches someone you have named; the transcript sorts out everyone else.');
        return;
      }
    } finally {
      _previewStarting = false;
    }
  }

  /// Stop feeding the preview; the future completes when its models are out of memory.
  Future<void> _detachPreview() {
    _previewRest?.cancel();
    _previewWanted = false;
    final live = preview;
    preview = null;
    recorder?.onAudio = null;
    if (live != null) _previewFreed = live.stop();
    return _previewFreed;
  }

  Future<void> _stopPreview(String why) async {
    final r = recorder;
    r?.trail?.add('live text off', seconds: r.seconds);
    if (mounted) setState(() => previewNote = why);
    await _detachPreview();
  }

  void toast(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  List<Meeting> get shown {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return meetings;
    return meetings.where((m) {
      final hay = '${m.title} ${dateWords(m.started)} ${m.names.values.join(' ')} ${m.text}'.toLowerCase();
      return q.split(RegExp(r'\s+')).every(hay.contains);
    }).toList();
  }

  /// The sentence a search found, shown under the meeting (MeetingRow.set_snippet).
  String? snippet(Meeting m) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return null;
    final words = q.split(RegExp(r'\s+'));
    for (final t in m.turns) {
      final text = t['text'] as String;
      for (final sentence in text.split(RegExp(r'(?<=[.?!])\s+'))) {
        if (words.any(sentence.toLowerCase().contains)) {
          return sentence.length > 140 ? '${sentence.substring(0, 140)}…' : sentence;
        }
      }
    }
    return null;
  }

  Widget recordBar(BuildContext context) {
    final r = recorder;
    if (r == null) return const SizedBox(height: 56);
    final auto = r.auto;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(children: [
        Row(children: [
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: r.busy ? Colors.grey.shade700 : const Color(0xFFC62828)),
            icon: Icon(r.busy ? Icons.stop : Icons.fiber_manual_record),
            label: Text(r.busy ? 'Stop' : 'Record'),
            onPressed: toggleRecord,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: DropdownButton<String>(
              isExpanded: true,
              value: r.offers(r.chosen) ? r.chosen! : '',
              items: [
                DropdownMenuItem(value: '', child: Text('Auto (${auto?.label ?? 'no microphone'})', overflow: TextOverflow.ellipsis)),
                for (final m in r.listedMics) DropdownMenuItem(value: m.id, child: Text(m.label, overflow: TextOverflow.ellipsis)),
              for (final hs in r.headsetChoices)
                DropdownMenuItem(
                    value: hs.id,
                    child: Tooltip(
                        message: "Turns on the headset's microphone while it records. The headphones sound like a phone call until it stops.",
                        child: Text(hs.label, overflow: TextOverflow.ellipsis))),
              ],
              onChanged: (v) {
                r.choose(v == null || v.isEmpty ? null : v);
                settings?.set('mic', v == null || v.isEmpty ? null : v);
              },
            ),
          ),
          IconButton(
            tooltip: 'Test the microphone: 5 seconds, then it plays back',
            icon: const Icon(Icons.graphic_eq),
            onPressed: r.busy ? null : () => showDialog(context: context, builder: (_) => MicTestDialog(recorder: r, player: player)),
          ),
          menu(context),
        ]),
        Row(children: [
          if (!onMobile)
            Tooltip(
              message: 'Tick for Teams, Zoom or Meet so the other side is recorded too. Headphones avoid an echo.',
              child: FilterChip(
                label: const Text('Online call'),
                selected: settings?.get<bool>('online') ?? false,
                onSelected: r.busy ? null : (v) => setState(() => settings?.set('online', v ? true : null)),
              ),
            ),
          const Spacer(),
          Tooltip(
            message: 'People: leave on Auto. If a meeting shows the wrong number of speakers, set the real number and redo the speakers.',
            child: DropdownButton<int>(
              value: settings?.get<int>('people') ?? 0,
              items: [
                const DropdownMenuItem(value: 0, child: Text('Auto')),
                for (var n = 1; n <= 15; n++) DropdownMenuItem(value: n, child: Text('$n ${n == 1 ? 'person' : 'people'}')),
              ],
              onChanged: (v) => setState(() => settings?.set('people', v == 0 ? null : v)),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget list(BuildContext context, {required bool wide}) {
    final items = shown;
    final rows = <Widget>[];
    String? last;
    for (final m in items) {
      final g = groupOf(m.started);
      if (g != last) {
        rows.add(Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(g, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary)),
        ));
        last = g;
      }
      rows.add(MeetingRow(
        meeting: m,
        selected: wide && m.id == selected,
        job: jobs[m.id],
        recording: recorder?.folder == m.folder,
        snippet: snippet(m),
        elapsed: recorder?.folder == m.folder ? recorder!.elapsed : null,
        onTap: () {
          openMeetingReference(m, null);
        },
        onLongPress: () => deleteFromList(m),
      ));
    }
    return Column(children: [
      recordBar(context),
      if (paths != null && allJob == null && modelsToGet(paths!.models).isNotEmpty) modelsCard(context),
      if (recovered.isNotEmpty) recoveredCard(context),
      if (allJob != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(allFraction == null ? '$allJob…' : '$allJob… ${(allFraction! * 100).round()}%', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: allFraction),
          ]),
        ),
      Padding(
        padding: const EdgeInsets.all(12),
        child: TextField(
          focusNode: search,
          decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search), hintText: 'Search titles, dates, names and words', border: OutlineInputBorder(), isDense: true),
          onChanged: (v) => setState(() => query = v),
        ),
      ),
      if (meetings.isNotEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(spacing: 8, children: [
            TextButton.icon(
              onPressed: meetings.any((meeting) => meeting.turns.isNotEmpty)
                  ? () => showLibraryReference(context, meetings: meetings, openPassage: openMeetingReference)
                  : null,
              icon: const Icon(Icons.question_answer_outlined, size: 18),
              label: const Text('Ask meetings'),
            ),
            if (GoogleAuth.available && meetingSync != null)
              TextButton.icon(
                onPressed: () => showMeetingSync(context, meetingSync!),
                icon: const Icon(Icons.sync, size: 18),
                label: const Text('Sync'),
              ),
            TextButton.icon(
              onPressed: () async {
                await showDialog(context: context, builder: (_) => const VoicesDialog());
                if (mounted) refresh();
              },
              icon: const Icon(Icons.people_outline, size: 18),
              label: const Text('Voices'),
            ),
          ]),
        ),
      Expanded(
        child: items.isEmpty
            ? Center(child: Text(meetings.isEmpty ? 'No meetings yet. Press Record.' : 'Nothing matches "$query".'))
            : ListView(children: rows),
      ),
    ]);
  }

  Widget detail(Meeting m) {
    final r = recorder;
    if (r != null && r.folder == m.folder) {
      return RecordingPanel(recorder: r, onStop: toggleRecord, lines: liveText.lines, note: previewNote);
    }
    final source = _sourcePassage?.id == m.id ? _sourcePassage : null;
    return MeetingView(
      key: ValueKey(m.id),
      meeting: m,
      player: player,
      job: jobs[m.id],
      libraryBusy: allJob != null,
      error: errors[m.id],
      missingModels: paths == null ? const [] : missingModels(paths!.models),
      modelsFolder: paths?.models ?? '',
      sourcePassage: source == null ? null : (seconds: source.seconds, serial: source.serial),
      onOpenSeries: () => showMeetingHistory(
        context,
        current: m,
        meetings: meetings,
        onChanged: () async {
          await refresh();
          meetingSync?.soon();
        },
        openMeeting: openMeetingReference,
      ),
      onTranscribe: () => transcribeMeeting(m),
      onRespeak: () => respeakMeeting(m),
      onAddSecond: () => addSecondRecording(m),
      onLearn: () => learn(m),
      onChanged: () {
        refresh();
        meetingSync?.soon();
      },
      onDeleted: () {
        setState(() => selected = null);
        if (_pageOpen == m.id) Navigator.of(context).pop(); // back to the list, not a deleted meeting
        refresh();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): toggleRecord,
        const SingleActivator(LogicalKeyboardKey.keyR, meta: true): toggleRecord,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () => search.requestFocus(),
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () => search.requestFocus(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: SafeArea(
            child: LayoutBuilder(builder: (context, size) {
              final wide = size.maxWidth >= 720;
              _wide = wide;
              if (!wide) return list(context, wide: false);
              final m = current;
              return Row(children: [
                SizedBox(width: 360, child: list(context, wide: true)),
                const VerticalDivider(width: 1),
                Expanded(
                  child: m == null
                      ? Center(child: Text('Choose a meeting, or press Record (Ctrl+R).', style: Theme.of(context).textTheme.titleMedium))
                      : detail(m),
                ),
              ]);
            }),
          ),
        ),
      ),
    );
  }
}

class MeetingRow extends StatelessWidget {
  const MeetingRow(
      {super.key,
      required this.meeting,
      required this.selected,
      required this.onTap,
      this.onLongPress,
      this.job,
      this.recording = false,
      this.elapsed,
      this.snippet});
  final Meeting meeting;
  final bool selected, recording;
  final Progress? job;
  final String? snippet;
  final ValueListenable<int>? elapsed; // the recording's length so far, while it records
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => elapsed == null
      ? _row(context, null)
      : ValueListenableBuilder<int>(valueListenable: elapsed!, builder: (context, s, _) => _row(context, s.toDouble()));

  Widget _row(BuildContext context, double? live) {
    final m = meeting, scheme = Theme.of(context).colorScheme;
    final (label, color) = recording
        ? ('Recording…', const Color(0xFFC62828))
        : job != null
            ? ('Transcribing ${(job!.fraction * 100).round()}%', scheme.tertiary)
            : m.working != null
                ? (m.working == 'speakers' ? 'Relabelling…' : 'Transcribing…', scheme.tertiary)
            : m.ready
                ? ('Ready', scheme.primary)
                : ('Unfinished', scheme.error);
    final conflictCopy = RegExp(r'-conflict-[0-9a-f]{10}(?:-[0-9]+)?$').hasMatch(m.id);
    final meta = [if (conflictCopy) 'Conflicting copy', whenText(m.started), clock(live ?? m.seconds), m.peopleText];
    return ListTile(
      selected: selected,
      onTap: onTap,
      onLongPress: onLongPress,
      title: Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
          [meta.where((s) => s.isNotEmpty).join(' · '), ?snippet].join('\n'),
          maxLines: snippet != null ? 3 : 1,
          overflow: TextOverflow.ellipsis),
      trailing: Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color)),
    );
  }
}
