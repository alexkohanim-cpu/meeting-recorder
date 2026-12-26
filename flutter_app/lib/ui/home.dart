import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as pth;
import 'package:url_launcher/url_launcher.dart';
import '../engine/naming.dart' show undoTidy;
import 'package:material_ui/material_ui.dart';
import '../engine/combine.dart' show decodeSecond;
import '../engine/import.dart';
import '../engine/job.dart';
import '../engine/library.dart';
import '../engine/library_index.dart';
import '../engine/library_search.dart';
import '../engine/plain_error.dart';
import '../engine/preview_text.dart';
import '../engine/meeting_notes.dart' show meetingNotesSourceDigest, namedPeople;
import '../engine/preview.dart';
import '../engine/quick_summary.dart';
import '../engine/recognizer.dart';
import '../engine/voice_check.dart' show undoVoiceCheck;
import '../record/player.dart';
import '../record/recorder.dart';
import 'library_search.dart';
import 'library_welcome.dart';
import 'live_notes.dart';
import 'follow_ups.dart';
import 'meeting_list.dart';
import 'meeting_view.dart';
import 'meeting_history.dart';
import 'calendars.dart';
import 'background.dart';
import '../record/stay_running.dart';
import 'decoder.dart';
import 'edit.dart';
import 'paths.dart';
import 'messages_above.dart';
import 'record_bar.dart';
import 'recording_panel.dart';
import '../engine/model_download.dart';
import '../engine/title_choice.dart' show nameFolder;
import '../engine/meeting_metadata.dart' show readMeetingMetadata;
import '../engine/title_hint.dart' show titleHintKey;
import '../sync/calendars.dart';
import '../sync/voice_sync.dart';
import '../sync/google_auth.dart';
import '../sync/meeting_sync_controller.dart';
import 'meeting_sync_dialog.dart';
import 'devices_help.dart';
import 'names_dialog.dart';
import 'settings.dart';
import 'shortcuts.dart';
import 'summary_model.dart';
import 'summary_queue.dart';
import 'summary_settings.dart';
import 'summary_upkeep.dart';
import 'voice_questions.dart';
import 'you.dart';

/// Replaced in tests: the real one needs the speech models.
@visibleForTesting
var startJob = runJob;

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
      unawaited(Calendars.instance.refresh());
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

  /// [left] was on the screen until now: names or words may be different from what its summary says.
  void _retryAfterClosingMeeting([String? left]) {
    final meeting = meetings.where((m) => m.id == left).firstOrNull;
    if (meeting != null) {
      _summaries.changed(meeting.folder);
      unawaited(_nameAgain(meeting.folder));
    }
    if (meetingSync?.waiting == true || meetingSync?.busy == true) meetingSync?.soon();
  }

  Paths? paths;
  Settings? settings;
  Recorder? recorder;
  MeetingSyncController? meetingSync;
  final player = Player();
  List<Meeting> meetings = [];
  List<LibraryEntry> entries = [];
  var followUps = followUpsButton(const [], null); // across all meetings
  final search = LibrarySearch();

  /// What the screen as a whole depends on. The recorder reports far more than this, several times a
  /// second: only the record bar and the recording itself listen to all of it.
  final _recording = ValueNotifier<(RecState, String?)>((RecState.idle, null));
  void _onRecorder() => _recording.value = (recorder!.state, recorder!.folder);

  /// The live text and its note: only the recording's own page redraws for them.
  final _live = ValueNotifier<int>(0);

  /// Bumped on every change: a meeting opened as its own page (phones, narrow windows) listens to it,
  /// since a pushed page is not rebuilt by this screen's setState (it froze on Android: the timer,
  /// the level meter and progress only moved when the page was left).
  final _changed = ValueNotifier<int>(0);

  /// The window is wide enough for the list and a meeting side by side (else a meeting is a page).
  bool _wide = true;
  String? _pageOpen; // the meeting shown as its own page, if any
  Route<void>? _page;
  bool _toPage = false; // the window became narrow: the meeting beside the list is to be a page
  ({String id, MeetingPlace place})? _place; // where someone is in the open meeting
  ({String id, double seconds, int serial})? _sourcePassage;
  int _passageSerial = 0;
  ({String id, String words, int serial})? _found; // the meeting opened from the search, and what was found there

  /// Holds the keyboard while a meeting is open beside the list, so its own shortcuts (Ctrl+F in the
  /// transcript) come before the library's.
  final _meetingFocus = FocusScopeNode();

  MeetingPlace _placeIn(String id) {
    if (_place?.id != id) _place = (id: id, place: MeetingPlace());
    return _place!.place;
  }

  /// The meeting is closed, or moves: what it was opened for is done, and must not be done again.
  void _opened() {
    _sourcePassage = null;
    _found = null;
  }

  /// The window has room for the list again: the page gives its place to the meeting beside it.
  void _besideList() {
    final page = _page;
    if (!mounted || page == null || !page.isCurrent) return;
    _page = null;
    _opened();
    selected = _pageOpen;
    Navigator.of(context).removeRoute(page);
    // One frame later: what was being typed on the page is saved when it goes, and is then read again.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _pageOpen = null);
        _meetingFocus.requestFocus();
      })
      ..scheduleFrame();
  }

  void openPage(Meeting m) {
    if (_pageOpen != null) return;
    _pageOpen = m.id;
    final page = _page = MaterialPageRoute<void>(
            builder: (_) => ValueListenableBuilder<int>(
                  valueListenable: _changed,
                  builder: (_, _, _) => CallbackShortcuts(bindings: _shortcuts(page: true), child: MessagesAbove(child: Scaffold(
                    // A meeting has the way back in its own first line; a recording has no title to put it beside.
                    appBar: recorder != null && recorder!.folder == meetings.where((x) => x.id == _pageOpen).firstOrNull?.folder ? AppBar() : null,
                    body: SafeArea(bottom: false, child: LayoutBuilder(builder: (context, size) {
                      if (size.maxWidth >= 720 && (ModalRoute.of(context)?.isCurrent ?? true)) {
                        WidgetsBinding.instance.addPostFrameCallback((_) => _besideList());
                      }
                      return Column(children: [
                      // Reading another meeting on a phone: the recording stays in sight, one tap away
                      if (_recordingMeeting != null && _recordingMeeting!.id != _pageOpen)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                          child: ListenableBuilder(
                            listenable: recorder!,
                            builder: (_, _) => RecordingStrip(recorder: recorder!, onOpen: _openRecording, onStop: toggleRecord),
                          ),
                        ),
                      Expanded(child: detail(meetings.where((x) => x.id == _pageOpen).firstOrNull ?? m, page: true)),
                    ]);
                    })),
                  ))),
                ));
    Navigator.of(context).push(page).whenComplete(() {
      if (_page != page) return; // the meeting is still open, beside the list
      final left = _pageOpen;
      _page = null;
      _pageOpen = null;
      _place = null;
      _opened();
      if (!mounted) return;
      unawaited(player.unload()); // the list has no button to stop it
      _retryAfterClosingMeeting(left);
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
    _open(meeting, seconds: seconds);
  }

  /// [find]: the words a search found, for the meeting to show.
  void _open(Meeting meeting, {double? seconds, String? find}) {
    final before = _pageOpen ?? selected;
    setState(() {
      selected = meeting.id;
      if (_pageOpen != null) _pageOpen = meeting.id;
      _found = find == null ? null : (id: meeting.id, words: find, serial: ++_passageSerial);
      _sourcePassage = seconds == null
          ? null
          : (id: meeting.id, seconds: seconds, serial: ++_passageSerial);
    });
    if (before != meeting.id) _retryAfterClosingMeeting(before);
    if (!_wide && _pageOpen == null) return openPage(meeting);
    if (_wide) _meetingFocus.requestFocus(); // before the meeting is built, so it can take the keys itself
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
    final open = player.path != null && player.path == m.playable;
    if (open) await player.unload();
    final error = await trash(m.folder);
    if (!mounted) return;
    if (error != null) {
      toast(error);
      if (open && selected == m.id) unawaited(player.load(m.playable)); // still here: it can play again
    }
    if (error == null) SummaryModel.instance.forget(m.folder);
    if (selected == m.id) setState(() => selected = null);
    refresh();
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _changed.value++;
  }
  String? selected;
  final jobs = <String, Progress>{};
  final errors = <String, String>{};
  Timer? timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _recording.addListener(() {
      setState(() {});
      _summaries.look();
    });
    SummaryModel.instance
      ..recording = (() => recorder?.busy ?? false)
      ..olderCount = (() => _withoutAccount().length)
      ..writeOlder = (() => setState(() => _summaries.addOlder([for (final m in _withoutAccount()) m.folder])));
    You.instance.addListener(_onYou);
    () async {
      final p = await Paths.resolve();
      final s = await Settings.load();
      SummaryModel.instance.load(
        model: s.get<String>('summary_model'),
        automatic: s.get<bool>('summary_auto') ?? false,
        offer: s.get<bool>('summary_offer') ?? true,
        declined: () => s.set('summary_offer', false),
        save: (model, automatic) {
          s.set('summary_model', model);
          s.set('summary_auto', automatic);
        },
      );
      You.instance.load(
        name: s.get<String>('your_name'),
        ask: s.get<bool>('your_name_ask') ?? true,
        save: (name, ask) {
          s.set('your_name', name);
          s.set('your_name_ask', ask ? null : false);
        },
      );
      if (!mounted) return;
      // The list first: finding the microphones can take a second.
      setState(() {
        paths = p;
        settings = s;
        library = LibraryIndex(p.notes, onChanged: _libraryChanged);
      });
      _checkModels();
      unawaited(refresh());
      unawaited(Calendars.instance.refresh());
      recovered = await compute(recoverUnfinished, p.notes);
      // One written to seconds ago was left alone (another window may be recording): look once more.
      _recoverLater = Timer(const Duration(seconds: 15), () {
        if (!mounted) return;
        final late = recoverUnfinished(p.notes, except: recorder?.folder);
        if (late.isEmpty) return;
        setState(() => recovered = [...recovered, ...late]);
        refresh();
      });
      final r = Recorder(chosen: s.get<String>('mic'), onBluetoothInUse: (m) => s.set('bt_restore', m.isEmpty ? null : m));
      VoiceSync.instance.onChanged = refresh; // names from other devices show in the list
      unawaited(VoiceSync.instance.start());
      StayRunning.onStop = () {
        if (recorder?.busy ?? false) toggleRecord(); // stop, then the transcript starts
      };
      await r.restoreBluetooth(Map<String, dynamic>.from(s.get<Map>('bt_restore') ?? {}));
      s.set('bt_restore', null);
      await r.refreshMics();
      if (!mounted) return r.dispose();
      player.prepare = r.readyToPlay;
      setState(() {
        recorder = r;
        r.addListener(_onRecorder);
        meetingSync = MeetingSyncController(p.notes, s, (folder) {
          final id = pth.basename(folder);
          return (r.busy && r.folder == folder) || jobs.containsKey(id);
        }, (folder) {
          final id = pth.basename(folder);
          return (_wide && id == selected) || id == _pageOpen;
        }, refresh, hold: () => r.busy);
      });
      meetingSync!.updateConflicts(entries.where((e) => e.conflictCopy).length); // the list was here first
      unawaited(meetingSync!.start());
      refresh();
      if (library!.complete) _refreshSummaries();
      timer = Timer.periodic(const Duration(seconds: 4), (_) {
        if (r.busy || !_visible) return; // the meeting being recorded comes first; Stop looks again
        refresh();
        _refreshSummaries();
        // Listing the microphones sets an iPad's sound up for recording again.
        if (!(Platform.isIOS && player.playing)) r.refreshMics();
        _checkModels();
      });
    }();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    You.instance.removeListener(_onYou);
    _previewRest?.cancel();
    _recoverLater?.cancel();
    preview?.stop();
    _summaries.dispose();
    timer?.cancel();
    meetingSync?.dispose();
    recorder?.removeListener(_onRecorder);
    recorder?.dispose();
    _changed.dispose();
    _recording.dispose();
    _live.dispose();
    _meetingFocus.dispose();
    search.dispose();
    player.dispose();
    super.dispose();
  }

  /// Completes when the list shows everything written before the call; [_libraryChanged] runs for
  /// each batch on the way.
  Future<void> refresh() async => library?.refresh();

  void _libraryChanged() {
    if (!mounted) return;
    final lib = library!;
    meetingSync?.updateConflicts(lib.entries.where((e) => e.conflictCopy).length);
    search.entries = lib.entries;
    setState(() {
      meetings = lib.meetings;
      entries = lib.entries;
      _countFollowUps();
    });
    if (!lib.complete) return;
    _refreshSummaries();
    _summaries.arrived(
      [for (final m in lib.meetings) if (m.turns.isNotEmpty && m.working == null) m.folder],
      settled: meetingSync?.caughtUp ?? false,
    );
  }

  void _countFollowUps() => followUps = followUpsButton([for (final e in entries) ...e.open], You.instance.name);
  void _onYou() => setState(_countFollowUps);

  /// Nothing that needs the computer or the meetings is going on.
  bool get _quiet =>
      mounted && _visible && !(recorder?.busy ?? false) && jobs.isEmpty && allJob == null && SummaryModel.instance.run == null;

  /// Meetings recorded with an earlier version, or synced from one, get today's quick summary, so the
  /// list and the follow-ups are useful without opening each of them.
  /// What another device wrote comes first: writing here a summary someone changed there makes a second
  /// copy of the meeting.
  final _summaryTried = <String>{};
  bool _refreshingSummaries = false;
  bool get _mayRefresh => _quiet && askingIn == null && (meetingSync?.caughtUp ?? false);
  Future<void> _refreshSummaries() async {
    if (_refreshingSummaries || !_mayRefresh) return;
    final old = [for (final e in entries) if (e.oldSummary && !_summaryTried.contains(e.id)) e.meeting];
    if (old.isEmpty) return;
    _refreshingSummaries = true;
    var changed = 0;
    try {
      await Future.delayed(const Duration(seconds: 1)); // opening the app comes first
      changed = await refreshQuickSummaries(old, idle: () => _mayRefresh, onDone: (m) => _summaryTried.add(m.id));
    } finally {
      _refreshingSummaries = false;
    }
    if (changed == 0 || !mounted) return;
    refresh();
    meetingSync?.soon();
  }


  Meeting? get current => meetings.where((m) => m.id == selected).firstOrNull;

  // Looked up now and then, not in build: each look checks a dozen files.
  List<String> _missing = const [];
  bool _modelsMissing = false;
  void _checkModels() {
    final p = paths;
    if (p == null || !mounted) return;
    final missing = missingModels(p.models), some = modelsToGet(p.models).isNotEmpty;
    if (some == _modelsMissing && listEquals(missing, _missing)) return;
    setState(() {
      _missing = missing;
      _modelsMissing = some;
    });
  }

  int get people => settings?.get<int>('people') ?? 0;
  int get threads => Platform.numberOfProcessors.clamp(2, 6);

  /// True when it is done.
  Future<bool> meetingJob(Meeting m, JobKind kind, String first, {String? second, void Function(String)? onFound}) async {
    final p = paths;
    if (p == null || jobs.containsKey(m.id)) return false;
    setState(() {
      jobs[m.id] = Progress(first, 0);
      errors.remove(m.id);
    });
    final what = {
      JobKind.respeak: 'Redoing speakers', JobKind.combine: 'Adding the second recording', JobKind.checkVoices: checkingVoices, //
    }[kind] ?? 'Transcribing';
    final error = await BackgroundWork.run(what, m.title, (work) =>
      whileWorking(m.folder, kind == JobKind.respeak || kind == JobKind.checkVoices ? 'speakers' : 'transcribing',
        () => startJob(kind, m.folder, p.models, second: second, people: people, threads: threads, stop: work.stop, onFound: onFound, onProgress: (pr) {
              work.progress(pr.fraction, pr.stage);
              if (mounted) setState(() => jobs[m.id] = kind == JobKind.checkVoices ? Progress(first, pr.fraction) : pr);
            })));
    if (!mounted) return false;
    if (error == null && kind == JobKind.transcribe) await _summarize(m);
    if (!mounted) return false;
    setState(() {
      jobs.remove(m.id);
      if (error != null && kind == JobKind.transcribe) errors[m.id] = error;
    });
    // A finished meeting has no place for it: its transcript is shown as it was.
    if (error != null && kind != JobKind.transcribe) toast('${m.title}: $error');
    refresh();
    meetingSync?.soon();
    unawaited(_summaries.look());
    return error == null;
  }

  bool _isOpen(String folder) => pth.basename(folder) == (_wide ? selected : _pageOpen);

  /// "Check who said what": listens again, gives passages to who said them, and says in one message what changed.
  Future<void> checkVoicesOf(Meeting m) async {
    var moved = 0;
    if (!await meetingJob(m, JobKind.checkVoices, checkingVoices, onFound: (n) => moved = int.tryParse(n) ?? 0) || !mounted) return;
    unawaited(learn(m));
    _summaries.changed(m.folder);
    final said = switch (moved) {
      0 => 'nothing had to move.',
      1 => 'moved 1 short passage to someone else.',
      _ => 'moved $moved short passages to someone else.',
    };
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(shortMessage(
        context,
        !_isOpen(m.folder) ? '${m.title}: $said' : moved == 0 ? 'Checked: $said' : 'M${said.substring(1)}',
        duration: const Duration(seconds: 20), // a minute later somebody may be looking elsewhere
        undo: moved == 0 ? null : () => undoCheckOf(m),
      ));
  }

  /// This app's own work is not in the folder's marker (workingOn), so both have to be asked.
  bool _isFree(Meeting m) => !jobs.containsKey(m.id) && allJob == null && workingOn(m.folder) == null;

  Future<void> undoCheckOf(Meeting m) async {
    if (!_isFree(m)) return toast(beingWorkedOn);
    final error = await undoVoiceCheck(m.folder);
    if (error == null) {
      try {
        // Or the next thing would be to offer the same check again. Questions from before it are still to be asked.
        if (readMeeting(Directory(m.folder))?.voiceCheck == null) putVoiceLineAway(m.folder, true);
      } catch (_) {}
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar(); // its own Undo was offered there
    toast(error ?? 'The check was undone.');
    refresh();
    if (error != null) return;
    meetingSync?.soon();
    unawaited(learn(m));
    _summaries.changed(m.folder);
  }

  /// The app's own title, from the calendars and regular meetings this device knows. True when it changed.
  Future<bool> _nameFromCalendars(String folder, {required bool fresh}) async {
    final calendars = Calendars.instance;
    // A calendar that is slow today must not hold up the transcript.
    await calendars.refresh(age: const Duration(minutes: 10)).timeout(const Duration(seconds: 10), onTimeout: () {});
    final events = calendars.events(), regular = calendars.regular, you = You.instance.name;
    return nameFolder(folder, fresh: fresh, events: events, regular: regular, you: you);
  }

  /// People were named, perhaps: that can say which event it was. Only for titles the app chose this way.
  Future<void> _nameAgain(String folder) async {
    try {
      if (readMeetingMetadata(folder)[titleHintKey] == null) return;
      if (await _nameFromCalendars(folder, fresh: false) && mounted) {
        refresh();
        meetingSync?.soon();
      }
    } catch (error) {
      debugPrint('Title left as it was: ${error.runtimeType}');
    }
  }

  Future<void> _summarize(Meeting meeting) async {
    try {
      await _nameFromCalendars(meeting.folder, fresh: true);
    } catch (error) {
      debugPrint('No title from the calendar: ${error.runtimeType}'); // the summary has one
    }
    try {
      if (await writeQuickSummary(meeting.folder)) _summaries.add(meeting.folder);
    } catch (_) {
      // A failed summary should leave the finished transcript ready to use.
      if (mounted) toast('The transcript is ready, but not its summary. Open the meeting and write the summary there.');
    }
  }

  late final _summaries = SummaryQueue(
    model: SummaryModel.instance,
    recording: () => recorder?.busy ?? false,
    transcribing: () => jobs.isNotEmpty || _settling,
    open: (folder) => folder == askingIn || _isOpen(folder),
    onWait: () => toast('The summary will be written when the recording is over.'),
    onDone: (meeting, error) {
      if (error != null) toast('${meeting.title}: $error');
      refresh();
      meetingSync?.soon();
    },
  );

  /// Meetings of the last two months that only have a list of sentences, newest first.
  List<Meeting> _withoutAccount() {
    final since = DateTime.now().subtract(const Duration(days: 60));
    return [
      for (final m in meetings)
        if (m.started.isAfter(since) && m.working == null && m.turns.isNotEmpty && !hasAccount(m)) m,
    ];
  }

  /// How far the older summaries are, for as long as it takes.
  Widget _olderProgress(BuildContext context) => ListenableBuilder(
    listenable: SummaryModel.instance,
    builder: (context, _) {
      final older = _summaries.older;
      if (older == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
        child: Row(children: [
          Expanded(
            child: Text('Writing summaries: ${older.done} of ${older.all} done', style: Theme.of(context).textTheme.bodySmall),
          ),
          TextButton(onPressed: () => setState(_summaries.stopOlder), child: const Text('Stop')),
        ]),
      );
    },
  );

  /// Recorded or imported before the speech models were here: written as soon as they are.
  final _waitingForModels = <String>{};

  Future<void> transcribeMeeting(Meeting m) async {
    _checkModels();
    if (_missing.isNotEmpty) {
      _waitingForModels.add(m.id); // an attempt could only fail; the meeting says what is missing
      return;
    }
    if (m.damaged && !jobs.containsKey(m.id)) {
      final error = setDamagedAside(m.folder);
      if (error != null) {
        refresh();
        return toast(error);
      }
    }
    await meetingJob(m, JobKind.transcribe, 'Starting');
  }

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
      });
      toast('${pth.basename(source)}: ${plainError('The file could not be read.', e, next: _playsElsewhere)}');
      return;
    }
    if (!mounted) return;
    setState(() => jobs.remove(m.id));
    await meetingJob(m, JobKind.combine, 'Lining up the second recording', second: '$raw\t${pth.basename(source)}');
  }

  Future<void> _lesson = Future.value(); // the last one asked for
  final _lessons = <String, Future<void>>{}; // the last one of each meeting
  final _taught = <String, Set<String>>{}; // by meeting, the voices that were told

  /// After a name is typed, confirmed or a passage moved: teach the voice library (engine.learn). One lesson after the
  /// other, so that the one after Undo takes back what the one before it taught.
  Future<void> learn(Meeting m) async {
    final p = paths;
    if (p == null) return;
    final learned = <String>{};
    Future<void> teach([_]) => startJob(JobKind.learn, m.folder, p.models, threads: 2, onFound: learned.add);
    final lesson = _lesson = _lessons[m.id] = _lesson.then(teach, onError: teach);
    await lesson;
    VoiceSync.instance.soon();
    if (!mounted || _lessons[m.id] != lesson) return; // another lesson about this meeting follows and tells
    final fresh = learned.difference(_taught[m.id] ?? const {});
    _taught[m.id] = learned;
    if (fresh.isNotEmpty) toast('The app now knows the voice of ${fresh.join(', ')}.');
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
    final error = await BackgroundWork.run('Suggesting names', 'All meetings', (work) =>
      runJob(JobKind.suggestAll, p.notes, p.models, threads: threads, stop: work.stop, onProgress: (pr) {
      work.progress(pr.fraction, pr.stage);
      if (mounted) setState(() => allFraction = pr.fraction);
    }, onFound: found.add));
    if (!mounted) return;
    setState(() => allJob = null);
    refresh();
    meetingSync?.soon();
    final named = found.where((f) => !f.split('\t').last.startsWith('!')).length;
    toast(error ?? (named == 0 ? 'No new suggestions: every voice the app knows is already named.' : 'Suggested $named name${named == 1 ? '' : 's'}, marked "?". Confirm them in each meeting.'));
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
      debugPrint('Speech models: ${e.runtimeType}');
      modelError = 'The download did not finish. Check the internet connection and the free space on this device. '
          'Then press Download models again: it continues where it stopped.';
    }
    await StayRunning.release('models');
    _checkModels();
    if (!mounted) return;
    setState(() => allJob = null);
    if (_missing.isNotEmpty) return;
    await _writeWaiting();
  }

  /// One after the other: each transcript needs over 1 GB of memory.
  Future<void> _writeWaiting() async {
    for (final id in _waitingForModels.toList()) {
      _waitingForModels.remove(id);
      final m = meetings.where((m) => m.id == id && (!m.ready || m.damaged)).firstOrNull;
      if (m != null && mounted) await transcribeMeeting(m);
    }
  }

  bool _unwrittenClosed = false; // the line about them was closed, until the app starts again

  /// Recordings of the last 30 days whose transcript was never written: the app was closed before the
  /// speech models were here, say. One that failed says so on its own page.
  List<Meeting> get _unwritten {
    if (_unwrittenClosed || _modelsMissing || _settling || jobs.isNotEmpty || allJob != null || (recorder?.busy ?? true)) return const [];
    final now = DateTime.now(), since = now.subtract(const Duration(days: 30));
    return [
      for (final e in entries)
        if (!e.ready && e.meeting.started.isAfter(since) && e.meeting.working == null && !errors.containsKey(e.id))
          if (e.meeting.audioToTranscribe case final audio? when !_growing(audio, now)) e.meeting,
    ];
  }

  /// Written to a moment ago: another window is still recording it (see recoverUnfinished).
  static bool _growing(String audio, DateTime now) {
    try {
      return now.difference(File(audio).lastModifiedSync()).abs() < const Duration(seconds: 10);
    } on FileSystemException {
      return true;
    }
  }

  Widget _unwrittenLine(BuildContext context, List<Meeting> unwritten) {
    final one = unwritten.length == 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
      child: Row(children: [
        Expanded(
          child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(one ? '1 recording has no transcript yet.' : '${unwritten.length} recordings have no transcript yet.',
                style: Theme.of(context).textTheme.bodyMedium),
            TextButton(
              style: TextButton.styleFrom(padding: EdgeInsets.zero), // in line with the text above it
              onPressed: () {
                _waitingForModels.addAll([for (final m in unwritten) m.id]);
                unawaited(_writeWaiting());
              },
              child: Text(one ? 'Write it now' : 'Write them now'),
            ),
          ]),
        ),
        IconButton(tooltip: 'Close', icon: const Icon(Icons.close), onPressed: () => setState(() => _unwrittenClosed = true)),
      ]),
    );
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

  /// [meeting]: on that meeting's own page, whose transcript is written when the models are here.
  Widget modelsCard(BuildContext context, {Meeting? meeting}) => Card(
        margin: meeting == null ? const EdgeInsets.fromLTRB(12, 8, 12, 0) : EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Set up transcripts', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
                'The app needs its speech models once (1.1 GB) to write transcripts on this device. '
                'You can record meanwhile.',
                style: Theme.of(context).textTheme.bodySmall),
            if (modelError != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(modelError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            const SizedBox(height: 8),
            FilledButton.icon(
              icon: const Icon(Icons.download),
              label: const Text('Download models'),
              onPressed: () {
                if (meeting != null) _waitingForModels.add(meeting.id);
                getModels();
              },
            ),
          ]),
        ),
      );

  /// What the download, or other work on all meetings, is doing.
  Widget allProgress(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(allFraction == null ? '$allJob…' : '$allJob… ${(allFraction! * 100).round()}%', style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 4),
        LinearProgressIndicator(value: allFraction),
      ]);

  static const _playsElsewhere = 'Check that it plays in another app, then add it again.';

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
        failed.add('${pth.basename(source)}: ${plainError('The file could not be read.', e, next: _playsElsewhere)}');
      }
      if (!mounted) return;
    }
    setState(() => allJob = null);
    await refresh();
    if (!mounted) return;
    if (failed.isNotEmpty) toast(failed.join('\n'));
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
    ScaffoldMessenger.of(context).showSnackBar(shortMessage(
      context,
      error ?? 'Gave $count short bits back in ${folders.length} meetings.',
      duration: const Duration(seconds: 20),
      persist: null,
      undo: folders.isEmpty
          ? null
          : () {
              for (final f in folders) {
                undoTidy(f);
              }
              meetingSync?.soon();
              refresh();
            },
    ));
  }

  Future<void> _showFollowUps() => showFollowUps(
        context,
        meetings: () => meetings,
        onChanged: () async {
          await refresh();
          meetingSync?.soon();
        },
        openMeeting: openMeetingReference,
        person: settings?.get<String>('follow_ups_person'),
        onPerson: (name) => settings?.set('follow_ups_person', name),
      );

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
            case 'you':
              final name = await askYourName(context, namedPeople(meetings).names);
              if (name != null) You.instance.set(name);
            case 'voices':
              await showDialog(context: context, builder: (_) => const VoicesDialog());
              refresh();
            case 'meeting-sync':
              final sync = meetingSync;
              if (sync != null) await showMeetingSync(context, sync);
            case 'summaries':
              await showSummarySettings(context);
            case 'calendars':
              await showCalendars(context);
            case 'names':
              await showDialog(context: context, builder: (_) => const NamesDialog());
            case 'devices':
              await DevicesHelp.show(context);
            case 'keys':
              await showShortcuts(context);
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
          const PopupMenuItem(value: 'you', child: Text('Your name…')),
          const PopupMenuItem(value: 'voices', child: Text('Voices…')),
          if (!onMobile) const PopupMenuItem(value: 'summaries', child: Text('Summary settings…')), // models run on a computer only
          // Sync is a button above the list once there is a list
          if (meetings.isEmpty && GoogleAuth.available && meetingSync != null)
            const PopupMenuItem(value: 'meeting-sync', child: Text('Sync meetings…')),
          const PopupMenuItem(value: 'calendars', child: Text('Calendars…')),
          const PopupMenuItem(value: 'names', child: Text('Names list…')),
          const PopupMenuItem(value: 'devices', child: Text('Using several devices')),
          if (!onMobile) const PopupMenuItem(value: 'keys', child: Text('Keyboard shortcuts')),
          if (!onMobile) const PopupMenuItem(value: 'notes', child: Text('Open notes folder')),
        ],
      );

  bool _settling = false; // a recording just ended and its transcript is about to start

  final _sinceStop = Stopwatch();

  Future<void> toggleRecord() async {
    if (_toggling) return;
    // Record comes up where Stop was: the second click of a double click must not start another recording.
    if (recorder?.busy ?? false) {
      _sinceStop
        ..reset()
        ..start();
    } else if (_sinceStop.isRunning && _sinceStop.elapsedMilliseconds < 500) {
      return;
    }
    _toggling = true;
    Future<void> Function()? then;
    try {
      then = await (recorder?.busy ?? false ? _stopRecording() : _startRecording());
    } finally {
      _toggling = false; // the button works again; what follows may take a while
    }
    _settling = true;
    try {
      await then?.call();
    } finally {
      _settling = false;
    }
    unawaited(_summaries.look());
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
    // A sound system or a file that does not answer must not keep a meeting from being recorded.
    await player.unload().timeout(const Duration(seconds: 1), onTimeout: () {});
    final error = await r.start(p.notes, online: !onMobile && (settings?.get<bool>('online') ?? false));
    if (error != null) {
      if (_wide || _pageOpen != null) unawaited(player.load(current?.playable)); // the open meeting can play again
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
        if (_pageOpen != null) {
          _pageOpen = selected; // started with the keyboard from a meeting's own page
        } else if (!_wide) {
          // a phone: show the recording (timer, meter, live text) instead of leaving the list up
          final m = meetings.where((x) => x.folder == folder).firstOrNull;
          if (m != null) WidgetsBinding.instance.addPostFrameCallback((_) => openPage(m));
        }
      });
      if (_wide) _meetingFocus.requestFocus();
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
          if (!mounted || r.folder != folder) return;
          liveText.add(line);
          _live.value++;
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

  void _openHit(SearchHit hit) => _open(hit.entry.meeting, find: hit.found);

  void _markMoment() {
    final made = LiveNotes.of(recorder!).mark();
    toast(made == null ? 'Could not save the mark. Try again.' : 'Marked at ${clock(made.seconds)}');
  }

  void _searchLibrary() {
    if (_pageOpen != null) Navigator.of(context).pop(); // the search is above the list
    final text = search.field.text;
    search.focus.requestFocus();
    search.field.selection = TextSelection(baseOffset: 0, extentOffset: text.length); // typing starts a new search
  }

  void toast(String text) => ScaffoldMessenger.of(context).showSnackBar(shortMessage(context, text));

  Meeting? get _recordingMeeting => recorder?.busy ?? false ? meetings.where((m) => m.folder == recorder!.folder).firstOrNull : null;

  void _openRecording() {
    final m = _recordingMeeting;
    if (m != null) openMeetingReference(m, null);
  }

  Widget recordBar(BuildContext context) {
    final r = recorder;
    if (r == null) return const SizedBox(height: 56);
    return ListenableBuilder(
      listenable: r,
      builder: (context, _) => RecordBar(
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
      ),
    );
  }

  /// What to do with all meetings at once.
  Widget tools(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: Wrap(spacing: 8, runSpacing: 4, children: [
          if (meetings.isNotEmpty)
            Tooltip(
              message: followUps.hint,
              child: FilledButton.tonalIcon(
                onPressed: _showFollowUps,
                icon: const Icon(Icons.checklist, size: 18),
                label: Text(followUps.number == 0 ? 'Follow-ups' : 'Follow-ups · ${followUps.number}'),
              ),
            ),
          if (meetings.any((meeting) => meeting.turns.isNotEmpty))
            TextButton.icon(
              onPressed: () => showLibraryReference(context, meetings: meetings, openPassage: openMeetingReference),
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
        ]),
      );

  Widget list(BuildContext context, {required bool wide}) {
    final reading = library?.started != true, unwritten = _unwritten;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      // Looking for something on a phone: the keyboard leaves room for little else.
      ListenableBuilder(
        listenable: search.active,
        builder: (context, _) =>
            !wide && search.active.value && !(recorder?.busy ?? false) ? const SizedBox.shrink() : recordBar(context),
      ),
      if (allJob != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: allProgress(context),
        ),
      if (meetings.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: LibrarySearchField(search: search, onOpen: _openHit),
        ),
      if (wide)
        ListenableBuilder(
          listenable: search,
          builder: (context, _) => search.hits == null ? tools(context) : const SizedBox.shrink(),
        ),
      Expanded(
        child: MeetingList(
          entries: entries,
          search: search,
          selected: wide ? selected : null,
          you: You.instance.name,
          jobs: jobs,
          recording: recorder?.folder,
          elapsed: recorder?.elapsed,
          onOpen: (entry, hit) => hit == null ? _open(entry.meeting) : _openHit(hit),
          onLongPress: (entry) => deleteFromList(entry.meeting),
          // These scroll away with the list: on a small phone they left no room for the meetings.
          header: [
            if (!wide) tools(context),
            if (_modelsMissing && allJob == null) modelsCard(context),
            if (recovered.isNotEmpty) recoveredCard(context),
            if (unwritten.isNotEmpty) _unwrittenLine(context, unwritten),
            _olderProgress(context),
          ],
          empty: reading
              ? const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('Opening your meetings…')))
              : wide
                  ? const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('Your recordings will appear here.')))
                  : welcome(record: false), // the button is right above it
        ),
      ),
    ]);
  }

  Widget welcome({bool record = true}) => LibraryWelcome(
        empty: meetings.isEmpty,
        onRecord: record && recorder?.busy == false ? toggleRecord : null,
        onImport: paths != null && allJob == null && recorder?.busy == false ? importFiles : null,
        onSync: !GoogleAuth.available || meetingSync == null ? null : () => showMeetingSync(context, meetingSync!),
      );

  Widget detail(Meeting m, {bool page = false}) {
    final r = recorder;
    if (r != null && r.folder == m.folder) {
      return ListenableBuilder(
        listenable: Listenable.merge([r, _live]),
        builder: (_, _) => RecordingPanel(recorder: r, onStop: toggleRecord, lines: liveText.lines, note: previewNote, listening: preview != null),
      );
    }
    final source = _sourcePassage?.id == m.id ? _sourcePassage : null;
    return MeetingView(
      key: ValueKey(m.id),
      meeting: m,
      player: player,
      job: jobs[m.id],
      libraryBusy: allJob != null,
      error: errors[m.id],
      missingModels: _missing,
      modelsFolder: paths?.models ?? '',
      getModels: _missing.isEmpty ? null : allJob != null ? allProgress(context) : modelsCard(context, meeting: m),
      find: _found?.id == m.id ? _found!.words : null,
      findSerial: _found?.id == m.id ? _found!.serial : 0,
      sourcePassage: source == null ? null : (seconds: source.seconds, serial: source.serial),
      place: _placeIn(m.id),
      people: () => peopleIn(meetings),
      onBack: page ? () => Navigator.of(context).maybePop() : null,
      onClose: !_wide ? null : () async {
        await player.unload();
        if (!mounted || selected != m.id) return;
        _place = null;
        setState(() => selected = null);
        _retryAfterClosingMeeting(m.id);
      },
      onOpenSeries: () => showMeetingHistory(
        context,
        current: m,
        meetings: meetings,
        series: {for (final e in entries) e.meeting.folder: e.series},
        onChanged: () async {
          await refresh();
          meetingSync?.soon();
        },
        openMeeting: openMeetingReference,
      ),
      onTranscribe: () => transcribeMeeting(m),
      onRespeak: () => respeakMeeting(m),
      onCheckVoices: () => checkVoicesOf(m),
      onUndoCheck: () => undoCheckOf(m),
      isFree: () => _isFree(m),
      onAddSecond: () => addSecondRecording(m),
      onLearn: () => learn(m),
      onChanged: () {
        refresh();
        meetingSync?.soon();
      },
      onDeleted: () {
        SummaryModel.instance.forget(m.folder);
        // Another one may have been opened while this one went to the Trash.
        if (selected == m.id) setState(() => selected = null);
        if (_pageOpen == m.id) Navigator.of(context).pop(); // back to the list, not a deleted meeting
        refresh();
      },
    );
  }

  /// The keys of the whole window. A meeting opened as its own page is not inside this one and needs them itself.
  Map<ShortcutActivator, VoidCallback> _shortcuts({bool page = false}) => {
        // Once per press: held down, it would start and stop recordings one after another.
        const SingleActivator(LogicalKeyboardKey.keyR, control: true, includeRepeats: false): toggleRecord,
        const SingleActivator(LogicalKeyboardKey.keyR, meta: true, includeRepeats: false): toggleRecord,
        // A meeting that can search its transcript takes Ctrl+F first; Ctrl+K is always the library.
        for (final key in [if (!page) LogicalKeyboardKey.keyF, LogicalKeyboardKey.keyK]) ...{
          SingleActivator(key, control: true): _searchLibrary,
          SingleActivator(key, meta: true): _searchLibrary,
        },
        // Also while another meeting is open; the recording's own page takes the keys first.
        if (recorder?.busy ?? false) ...markShortcuts(_markMoment),
      };

  @override
  Widget build(BuildContext context) {
    final onTop = ModalRoute.of(context)?.isCurrent ?? true;
    return CallbackShortcuts(
      bindings: _shortcuts(),
      child: Focus(
        autofocus: true,
        includeSemantics: false, // else a screen reader takes the whole window for one thing
        child: MessagesAbove(child: Scaffold(
          body: SafeArea(
            child: LayoutBuilder(builder: (context, size) {
              final wide = size.maxWidth >= 720;
              if (wide != _wide) _toPage = !wide && current != null;
              _wide = wide;
              if (_toPage && onTop) { // else when the question on top of this window is answered
                _toPage = false;
                _opened();
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  final m = current;
                  if (mounted && !_wide && m != null) openPage(m);
                });
              }
              if (!wide) return list(context, wide: false);
              final m = _pageOpen == null ? current : null; // a page on its way here comes in the next frame
              return Row(children: [
                SizedBox(width: 360, child: list(context, wide: true)),
                const VerticalDivider(width: 1),
                Expanded(
                  child: FocusScope(
                    node: _meetingFocus,
                    child: m != null
                        ? detail(m)
                        : library?.started == true && _pageOpen == null
                            ? welcome()
                            : const SizedBox.shrink(),
                  ),
                ),
              ]);
            }),
          ),
        )),
      ),
    );
  }
}
