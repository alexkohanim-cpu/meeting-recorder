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
import 'library_welcome.dart';
import 'meeting_view.dart';
import 'meeting_history.dart';
import 'background.dart';
import '../record/stay_running.dart';
import 'decoder.dart';
import 'edit.dart';
import 'paths.dart';
import 'record_bar.dart';
import 'recording_panel.dart';
import '../engine/model_download.dart';
import '../sync/voice_sync.dart';
import '../sync/google_auth.dart';
import '../sync/meeting_sync_controller.dart';
import 'meeting_sync_dialog.dart';
import 'devices_help.dart';
import 'names_dialog.dart';
import 'settings.dart';

final _conflictCopy = RegExp(r'-conflict-[0-9a-f]{10}(?:-[0-9]+)?$');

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
    if (state == AppLifecycleState.resumed) {
      refresh();
      meetingSync?.soon();
    }
    // Give queued edits a chance to leave before a mobile OS suspends us (not during a recording).
    // If suspended, the next resume will retry the immutable objects.
    if (state == AppLifecycleState.paused && meetingSync?.pending == true) {
      unawaited(meetingSync!.syncNow());
    }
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

  void _retryAfterClosingMeeting() {
    if (meetingSync?.waiting == true || meetingSync?.busy == true) meetingSync?.soon();
  }

  Paths? paths;
  Settings? settings;
  Recorder? recorder;
  MeetingSyncController? meetingSync;
  final player = Player();
  List<Meeting> meetings = [];
  Map<String, String> get previews => library?.previews ?? const {};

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
                    body: Column(children: [
                      // Reading another meeting on a phone: the recording stays in sight, one tap away
                      if (_recordingMeeting != null && _recordingMeeting!.id != _pageOpen)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                          child: RecordingStrip(recorder: recorder!, onOpen: _openRecording, onStop: toggleRecord),
                        ),
                      Expanded(child: detail(meetings.where((x) => x.id == _pageOpen).firstOrNull ?? m)),
                    ]),
                  ),
                )))
        .whenComplete(() {
          _pageOpen = null;
          if (mounted) _retryAfterClosingMeeting();
        });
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
    if (selected != meeting.id) _retryAfterClosingMeeting();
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
        library = LibraryIndex(p.notes, previewOf: recapPreview);
        settings = s;
        recorder = r;
        meetingSync = MeetingSyncController(p.notes, s, (folder) {
          final id = pth.basename(folder);
          return (r.busy && r.folder == folder) || jobs.containsKey(id);
        }, (folder) {
          final id = pth.basename(folder);
          return (_wide && id == selected) || id == _pageOpen;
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
    if (!mounted || identical(meetings, lib.meetings)) return;
    meetingSync?.updateConflicts(lib.meetings.where((m) => _conflictCopy.hasMatch(m.id)).length);
    setState(() => meetings = lib.meetings);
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
      saveMeetingNotes(current, draft, checkPrevious: true);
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
            Text('Set up offline transcription', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
                'Download the speech models once (1.1 GB). You can record during setup. '
                'Transcription runs on this device. Cloud sync is optional.',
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
    if (!mounted) return;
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
    meetingSync?.soon();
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
                meetingSync?.soon();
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
          const PopupMenuDivider(),
          const PopupMenuItem(value: 'suggest', child: Text('Suggest names in all meetings')),
          const PopupMenuItem(value: 'tidy', child: Text('Tidy short bits in all meetings')),
          const PopupMenuDivider(),
          // Voices and Sync are buttons above the list once there is a list
          if (meetings.isEmpty) const PopupMenuItem(value: 'voices', child: Text('Voices…')),
          if (meetings.isEmpty && GoogleAuth.available && meetingSync != null)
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
            : 'A rough draft. The transcript with names is written when you stop.');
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
      final hay = '${m.title} ${dateWords(m.started)} ${m.names.values.join(' ')} ${m.text} ${previews[m.id] ?? ''}'.toLowerCase();
      return q.split(RegExp(r'\s+')).every(hay.contains);
    }).toList();
  }

  /// The sentence a search found, shown under the meeting (MeetingRow.set_snippet).
  String? snippet(Meeting m) {
    final q = query.trim().toLowerCase();
    final preview = previews[m.id];
    if (q.isEmpty) return preview;
    final words = q.split(RegExp(r'\s+'));
    if (preview != null && words.any(preview.toLowerCase().contains)) return preview;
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

  Meeting? get _recordingMeeting => recorder?.busy ?? false ? meetings.where((m) => m.folder == recorder!.folder).firstOrNull : null;

  void _openRecording() {
    final m = _recordingMeeting;
    if (m != null) openMeetingReference(m, null);
  }

  Widget recordBar(BuildContext context) {
    final r = recorder;
    if (r == null) return const SizedBox(height: 56);
    return RecordBar(
      recorder: r,
      menu: menu(context),
      onRecord: toggleRecord,
      onOpenRecording: _openRecording,
      onChooseMic: (id) {
        r.choose(id);
        settings?.set('mic', id);
      },
      onTestMic: () => showDialog(context: context, builder: (_) => MicTestDialog(recorder: r, player: player)),
      people: settings?.get<int>('people') ?? 0,
      onPeople: (n) => setState(() => settings?.set('people', n == 0 ? null : n)),
      online: onMobile ? null : settings?.get<bool>('online') ?? false,
      onOnline: (v) => setState(() => settings?.set('online', v ? true : null)),
    );
  }

  Widget list(BuildContext context, {required bool wide}) {
    final items = shown;
    // These scroll away with the list: on a small phone they left no room for the meetings.
    final rows = <Widget>[
      if (paths != null && allJob == null && modelsToGet(paths!.models).isNotEmpty) modelsCard(context),
      if (recovered.isNotEmpty) recoveredCard(context),
    ];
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
              prefixIcon: Icon(Icons.search), hintText: 'Search meetings and summaries', border: OutlineInputBorder(), isDense: true),
          onChanged: (v) => setState(() => query = v),
        ),
      ),
      if (meetings.isNotEmpty || (GoogleAuth.available && meetingSync != null))
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(spacing: 8, children: [
            if (meetings.isNotEmpty) TextButton.icon(
              onPressed: meetings.any((meeting) => meeting.turns.isNotEmpty)
                  ? () => showLibraryReference(context, meetings: meetings, openPassage: openMeetingReference)
                  : null,
              icon: const Icon(Icons.question_answer_outlined, size: 18),
              label: const Text('Ask meetings'),
            ),
            if (GoogleAuth.available && meetingSync != null)
              ListenableBuilder(
                listenable: meetingSync!,
                builder: (context, _) {
                  final sync = meetingSync!;
                  return TextButton.icon(
                    onPressed: () => showMeetingSync(context, sync),
                    icon: Icon(sync.needsAttention ? Icons.cloud_off_outlined
                        : sync.current ? Icons.cloud_done_outlined : Icons.sync, size: 18),
                    label: Text(sync.status),
                  );
                },
              ),
            if (meetings.isNotEmpty) TextButton.icon(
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
        child: ListView(children: [
          ...rows,
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.all(32),
              child: Text(meetings.isEmpty ? 'Your recordings will appear here.' : 'Nothing matches "$query".', textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium),
            ),
        ]),
      ),
    ]);
  }

  Widget detail(Meeting m) {
    final r = recorder;
    if (r != null && r.folder == m.folder) {
      return RecordingPanel(recorder: r, onStop: toggleRecord, lines: liveText.lines, note: previewNote, listening: preview != null);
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
      onClose: !_wide ? null : () async {
        await player.unload();
        if (!mounted || selected != m.id) return;
        setState(() => selected = null);
        _retryAfterClosingMeeting();
      },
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
                      ? LibraryWelcome(
                          empty: meetings.isEmpty,
                          onImport: paths != null && allJob == null && recorder?.busy == false ? importFiles : null,
                          onSync: !GoogleAuth.available || meetingSync == null ? null
                              : () => showMeetingSync(context, meetingSync!),
                        )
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
                ? ('', scheme.primary) // the normal case needs no label
                : ('Unfinished', scheme.error);
    final conflictCopy = _conflictCopy.hasMatch(m.id);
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
      trailing: label.isEmpty ? null : Text(label, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: color)),
    );
  }
}
