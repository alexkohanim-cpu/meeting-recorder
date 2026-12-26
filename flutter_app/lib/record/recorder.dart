// Recording: the microphone to a crash-safe audio.wav in a new meeting folder (16 kHz mono), with
// the desktop's microphone rules: Auto picks USB > built-in > Bluetooth, the list refreshes itself,
// a mic can be switched mid-recording, and an unplugged mic falls back to the next best one.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:material_ui/material_ui.dart' show ChangeNotifier, ValueNotifier;
import 'package:path/path.dart' as p;
import 'package:record/record.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../engine/meeting_metadata.dart';
import '../engine/mics.dart';
import '../engine/mix.dart';
import '../engine/plain_error.dart';
import '../engine/wav_writer.dart';
import 'bluetooth.dart';
import 'computer_sound.dart';
import 'recording_log.dart';
import 'stay_running.dart';

enum RecState { idle, recording, paused }

class Mic {
  Mic(this.device) : label = micLabel(device.id, device.label, type: device.type.name);
  final InputDevice device;
  final String label;
  String get id => device.id;
}

String folderStamp(DateTime d) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)}_${two(d.hour)}${two(d.minute)}${two(d.second)}';
}

String localIso(DateTime d) => folderStamp(d).replaceFirst('_', 'T').replaceFirstMapped(
    RegExp(r'T(\d{2})(\d{2})(\d{2})$'), (m) => 'T${m[1]}:${m[2]}:${m[3]}');

class Recorder extends ChangeNotifier {
  Recorder({this.chosen, Bluetooth? bluetooth, this.onBluetoothInUse, AudioRecorder? recorder, bool? closeToPause})
      : bt = bluetooth ?? Bluetooth(),
        _rec = recorder ?? AudioRecorder(),
        _closeToPause = closeToPause ?? Platform.isLinux;

  final AudioRecorder _rec;

  /// Linux pauses by freezing the program that records, but the sound server goes on listening for it
  /// and hands over everything said during the pause at Resume. There, Pause closes the microphone.
  final bool _closeToPause;
  List<Mic> mics = [];
  String? chosen; // a mic id, a Bluetooth headset ('bt:<card>'), or null for Auto
  final Bluetooth bt;
  List<Headset> _offHeadsets = []; // connected headsets playing music, their mic off
  final btInUse = <String, String?>{}; // headset card -> the music profile to give back
  final _btNames = <String, String>{};
  /// Save [btInUse] (settings 'bt_restore'), so a killed app's headset gets its music back next start.
  final void Function(Map<String, String?>)? onBluetoothInUse;
  bool _testing = false;
  RecState state = RecState.idle;
  String? folder;
  String? activeId;
  String note = '';
  double level = 0; // 0..1 for the meter
  /// The meter on its own, so it can redraw smoothly without the rest of the window (a phone
  /// could not rebuild the whole screen for every bit of sound). So does the timer, once a second.
  /// Listeners of the recorder itself hear about everything else as it happens.
  final meter = ValueNotifier<double>(0);
  final elapsed = ValueNotifier<int>(0); // whole seconds recorded

  /// The system took the microphone (a phone call, another app): nothing is recorded until it gives
  /// it back, which the recorder keeps asking for.
  bool interrupted = false;
  StreamSubscription<RecordState>? _states;
  DateTime? _lastChunk; // sound arrives many times a second, even in a silent room
  DateTime? _lastTry;
  bool _checking = false, _full = false, _resuming = false;
  bool _stopping = false; // Stop was pressed: nothing may open the microphone again
  bool _streamOver = false; // nothing left to resume: Resume opens the microphone again
  int _checks = 0;
  RecordingLog? trail;

  /// No sound at all for this long means the microphone's stream died, not that the room is quiet.
  static const stalled = Duration(seconds: 8);
  static const tryAgain = Duration(seconds: 10);
  DateTime? _lastSound;
  WavWriter? _wav;
  StreamSubscription<Uint8List>? _sub;
  Timer? _poll;
  bool _switching = false;
  ComputerSound? _computer; // Online call: the other side, mixed into audio.wav
  SoundMixer? _mixer;
  StreamSubscription<Uint8List>? _computerSub;
  bool get withComputerSound => _computer != null;
  String _noSound = ''; // why an online call records only the microphone
  /// The note is about something to act on (nothing heard, the microphone lost or taken, only half a call).
  bool get needsAttention =>
      state == RecState.recording && (interrupted || _noSound.isNotEmpty || (note != _recordingNote && !note.startsWith('Switched')));
  DateTime? _noteUntil; // "The microphone was disconnected: now recording from ..." is news for a while only

  /// Every chunk as recorded, for the live preview.
  void Function(Uint8List pcm)? onAudio;

  double get seconds => _wav?.seconds ?? 0;
  bool get busy => state != RecState.idle;

  Mic? get auto => bestMic<Mic>(mics, (m) => m.id, (m) => m.device.label, (m) => m.device.type.name);
  Mic? get wanted => (chosen?.startsWith('bt:') ?? false) ? (_headsetMic(chosen!.substring(3)) ?? auto) : (mics.where((m) => m.id == chosen).firstOrNull ?? auto);
  String nameOf(String? id) {
    final card = btInUse.keys.where((c) => _headsetMic(c)?.id == id).firstOrNull;
    if (card != null) return headsetChoices.firstWhere((h) => h.card == card).label;
    return mics.where((m) => m.id == id).firstOrNull?.label ?? 'the microphone';
  }

  /// The mic of a headset this app switched on.
  Mic? _headsetMic(String card) {
    final address = card.split('.').skip(1).join('.');
    return mics.where((m) => m.id.startsWith('bluez_input.') && m.id.contains(address)).firstOrNull;
  }

  /// The microphones to list: a headset this app switched on shows as its headset entry instead.
  List<Mic> get listedMics => [for (final m in mics) if (!btInUse.keys.any((c) => _headsetMic(c) == m)) m];

  /// Bluetooth headsets to offer as "use its mic": those playing music, and those switched on here.
  List<Headset> get headsetChoices => [
        ..._offHeadsets,
        for (final card in btInUse.keys)
          if (!_offHeadsets.any((h) => h.card == card)) Headset(card, _btNames[card] ?? 'Bluetooth headset'),
      ];

  /// Is [id] something the list offers now (a mic or a headset)?
  bool offers(String? id) => listedMics.any((m) => m.id == id) || headsetChoices.any((h) => h.id == id);

  /// When the chosen entry is a headset whose mic is off, switch it on. Returns a sentence to show
  /// when that failed (Auto records instead), else null.
  Future<String?> _headsetOn() async {
    final c = chosen;
    if (c == null || !c.startsWith('bt:')) return null;
    final card = c.substring(3);
    if (_headsetMic(card) != null) return null;
    try {
      final (_, before) = await bt.micOn(card);
      if (!btInUse.containsKey(card)) {
        btInUse[card] = before;
        onBluetoothInUse?.call(Map.of(btInUse));
      }
      await refreshMics();
      return _headsetMic(card) == null ? _headsetOff : null;
    } on StateError {
      return _headsetOff;
    }
  }

  static const _headsetOff = "The headset's microphone did not turn on, so Auto is used. "
      'To use the headset, connect it again, then choose it in the list of microphones.';

  /// Give headsets their music quality back once nothing records from their mic (release_bluetooth).
  Future<void> releaseBluetooth() async {
    if (_testing) return;
    for (final card in btInUse.keys.toList()) {
      if (busy && _headsetMic(card)?.id == activeId && activeId != null) continue;
      final before = btInUse.remove(card);
      if (before != null) await bt.setProfile(card, before);
    }
    onBluetoothInUse?.call(Map.of(btInUse));
  }

  /// The app closed while a headset's mic was on (restore_bluetooth_left_on).
  Future<void> restoreBluetooth(Map<String, dynamic> left) async {
    for (final e in left.entries) {
      if (e.value is String && headsetProfiles.contains(await bt.profile(e.key))) await bt.setProfile(e.key, e.value as String);
    }
  }

  Future<void> refreshMics() async {
    try {
      final list = await _rec.listInputDevices();
      final next = [
        for (final d in list)
          if (!d.id.endsWith('.monitor')) Mic(d)
      ];
      final heads = Bluetooth.supported ? await bt.headsets() : <Headset>[];
      for (final h in heads) {
        _btNames[h.card] = h.name;
      }
      final changed = next.map((m) => m.id).join('|') != mics.map((m) => m.id).join('|') ||
          heads.map((h) => h.card).join('|') != _offHeadsets.map((h) => h.card).join('|');
      mics = next;
      _offHeadsets = heads;
      if (changed) notifyListeners();
    } catch (_) {}
  }

  /// Before playing on an iPhone or iPad: a recording leaves the sound set up for recording, which keeps
  /// it on the device's own speaker. Set up for playback, it follows the headphones or speaker that are
  /// connected. Never while recording, that would cut the microphone. The next recording sets it back.
  Future<void> readyToPlay() async {
    if (!Platform.isIOS || busy || _testing) return;
    await _rec.ios?.setAudioSessionCategory(category: IosAudioCategory.playback, options: const []);
    await _rec.ios?.setAudioSessionActive(true);
  }

  RecordConfig _config(Mic? mic) => RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
        device: mic?.device,
        autoGain: false,
        echoCancel: false,
        noiseSuppress: false,
        // The defaults pause and wait for the app to ask again, so answering a call ended the
        // recording while the screen still said "Recording".
        // On Android this follows who may play sound, not who has the microphone: a video in another app
        // would stop the recording. There a call records silence, and the silence warning says so.
        audioInterruption: Platform.isAndroid ? AudioInterruptionMode.none : AudioInterruptionMode.pauseResume,
        audioRouteChange: AudioRouteChangeMode.follow,
        iosConfig: const IosRecordConfig(categoryOptions: [
          IosAudioCategoryOption.mixWithOthers,
          IosAudioCategoryOption.defaultToSpeaker,
        ]),
      );

  /// Start a new meeting in [notes]. Returns an error sentence, or null.
  String get _recordingNote =>
      'Recording from ${nameOf(activeId)}${withComputerSound ? ' and the computer\'s sound' : ''}.$_noSound';

  /// Start a new meeting in [notes]; [online] also records the computer's own sound (the other side
  /// of a Teams or Zoom call). Returns an error sentence, or null.
  Future<String?> start(String notes, {String? source, bool online = false}) async {
    if (busy) return null;
    if (!await _rec.hasPermission()) {
      return 'Meeting Recorder may not use the microphone. Allow it in the system settings, then try again.';
    }
    await refreshMics();
    final now = DateTime.now();
    final dir = Directory(p.join(notes, folderStamp(now)));
    try {
      dir.createSync(recursive: true);
      File(p.join(dir.path, 'meeting.json')).writeAsStringSync(jsonEncode({
        'started': localIso(now),
        'started_utc': now.toUtc().toIso8601String(),
        'source': source ?? Platform.operatingSystem,
        'finished': false,
      }));
      _wav = WavWriter(p.join(dir.path, 'audio.wav'));
    } on FileSystemException catch (e) {
      return plainError('Could not start recording.', e); // often no space left
    }
    folder = dir.path;
    elapsed.value = 0;
    interrupted = _full = _stopping = false;
    _checks = 0;
    trail = RecordingLog(dir.path);
    _states ??= _rec.onStateChanged().listen(_onState, onError: (Object _) {});
    _lastSound = DateTime.now();
    final problem = await _headsetOn();
    try {
      await _open(wanted);
    } catch (e) {
      await _close();
      _wav?.close();
      _wav = null;
      trail = null;
      folder = null;
      try {
        dir.deleteSync(recursive: true); // nothing was recorded: not a recording "cut short" next time
      } on FileSystemException {
        // left as an empty meeting
      }
      return plainError('Could not start recording.', e,
          next: 'Check that a microphone is connected and no other app is using it, then press Record again.');
    }
    _noSound = '';
    if (online) {
      final computer = await ComputerSound.start();
      if (computer == null) {
        _noSound = ' This computer cannot record its own sound yet, so only the microphone is recorded: '
            'put the call on the speakers.';
      } else {
        _computer = computer;
        _mixer = SoundMixer();
        _computerSub = computer.stream.listen((chunk) {
          if (state == RecState.recording) _mixer?.addComputer(chunk);
        });
      }
    }
    state = RecState.recording;
    trail?.add('started', seconds: 0);
    note = problem == null ? _recordingNote : '$problem $_recordingNote';
    WakelockPlus.enable().catchError((_) {});
    await StayRunning.hold('record', 'Recording', mic: true); // Android: on with the screen off
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
    notifyListeners();
    return null;
  }

  Future<void> _open(Mic? mic) async {
    final stream = await _rec.startStream(_config(mic));
    activeId = mic?.id;
    _lastChunk = DateTime.now();
    _streamOver = false;
    void lost() {
      _streamOver = true;
      _lastChunk = DateTime.fromMillisecondsSinceEpoch(0); // the next check opens it again
    }
    _sub = stream.listen((chunk) {
      _lastChunk = DateTime.now();
      if (state == RecState.paused) return; // Paused means nothing is recorded, whatever the system does
      final mixed = _mixer?.mix(chunk) ?? chunk; // the meter and the silence warning stay on the mic
      try {
        _wav?.add(mixed);
      } on FileSystemException {
        _storageFull();
        return;
      }
      if (state == RecState.recording) onAudio?.call(mixed);
      final d = ByteData.sublistView(chunk);
      var s = 0.0;
      final n = chunk.length ~/ 2;
      for (var i = 0; i < n; i++) {
        final v = d.getInt16(i * 2, Endian.little) / 32768;
        s += v * v;
      }
      final rms = n > 0 ? sqrt(s / n) : 0.0;
      if (rms > 0.004) _lastSound = DateTime.now();
      final db = 20 * log(max(rms, 1e-6)) / ln10;
      level = ((db + 60) / 60).clamp(0.0, 1.0);
      meter.value = level;
      elapsed.value = seconds.floor();
    }, onError: (Object _) => lost(), onDone: lost);
  }

  /// The system paused, resumed or ended the recording by itself.
  void _onState(RecordState now) {
    if (now == RecordState.stop && !_switching) _streamOver = true;
    if (_stopping) return;
    if (state == RecState.paused && now == RecordState.record && !_resuming && !_switching) {
      // Paused during a call: the system starts the microphone again after it, but the user did not.
      _rec.pause().catchError((Object _) {});
      return;
    }
    if (state != RecState.recording || _switching) return; // our own Pause, Stop or change of mic
    switch (now) {
      case RecordState.pause:
        if (interrupted) return;
        interrupted = true;
        _lastTry = DateTime.now();
        level = 0;
        meter.value = 0;
        trail?.add('interrupted', seconds: seconds);
        note = 'A call or another app is using the microphone. Recording goes on by itself when it is free.';
      case RecordState.record:
        if (!interrupted) return;
        interrupted = false;
        _lastSound = _lastChunk = DateTime.now();
        trail?.add('recording again', seconds: seconds);
        note = _recordingNote;
      case RecordState.stop:
        // Perhaps only the old stream of a microphone just changed. If it is the current one, no more
        // sound comes and the watchdog opens it again.
        interrupted = false;
        trail?.add('stream ended', seconds: seconds);
        return;
    }
    notifyListeners();
  }

  void _storageFull() {
    if (_full) return;
    _full = true;
    trail?.add('storage full', seconds: seconds);
    pause().then((_) {
      note = 'This device is out of storage, so recording is paused. Everything so far is saved. '
          'Free some space, then press Resume.';
      notifyListeners();
    });
  }

  Future<void> _close() async {
    _streamOver = true;
    await _sub?.cancel();
    _sub = null;
    try {
      await _rec.stop();
    } catch (_) {}
  }

  /// Every 2 s: the mic list, a vanished mic (fall back), and silence.
  Future<void> _check() async {
    if (!busy || _switching || _checking) return;
    _checking = true;
    try {
      await _look();
    } finally {
      _checking = false;
    }
  }

  Future<void> _look() async {
    final now = DateTime.now();
    if (_checks++ % 30 == 0) trail?.add(state.name, seconds: seconds); // once a minute
    if (state == RecState.recording && interrupted) {
      // Not every interruption says when it is over. While a call has the microphone this just fails.
      if (now.difference(_lastTry ?? now) < tryAgain) return;
      _lastTry = now;
      try {
        await _rec.resume();
      } catch (_) {}
      return;
    }
    if (state == RecState.recording && now.difference(_lastChunk ?? now) >= stalled) {
      trail?.add('microphone stopped answering', seconds: seconds);
      await refreshMics();
      if (state == RecState.recording && !_switching) await _switch(wanted, because: 'The microphone stopped answering');
      return;
    }
    if (_checks.isOdd) await refreshMics();
    if (!busy || _switching) return;
    if (state == RecState.recording && activeId != null && !mics.any((m) => m.id == activeId)) {
      final gone = note;
      await _switch(auto, because: 'The microphone was disconnected');
      if (note == gone) notifyListeners();
      return;
    }
    if (state == RecState.recording && _lastSound != null && DateTime.now().difference(_lastSound!).inSeconds >= 15) {
      note = 'No sound for 15 seconds from ${nameOf(activeId)}. Pick another microphone if it is the wrong one.';
      notifyListeners();
    } else if (state == RecState.recording && (note.startsWith('No sound') || (_noteUntil?.isBefore(now) ?? false))) {
      _noteUntil = null;
      note = _recordingNote;
      notifyListeners();
    }
  }

  Future<void>? _switchRun; // a change of microphone or a Resume under way; Stop waits for it
  int _session = 0; // counts recordings, so nothing left over from one opens the microphone in the next

  Future<void> _switch(Mic? mic, {required String because}) async {
    if (_switching || _stopping || state != RecState.recording) return;
    _switching = true;
    final run = _switchRun = _reopen(mic, because);
    await run;
  }

  Future<void> _reopen(Mic? mic, String because) async {
    final session = _session;
    bool over() => _stopping || session != _session || state != RecState.recording;
    try {
      await _close();
      if (over()) return; // Stop or Pause came first
      await _open(mic);
      if (over()) {
        await _close();
        return;
      }
      _lastSound = DateTime.now();
      note = '$because${because.endsWith('.') ? ' Now' : ': now'} recording from ${nameOf(activeId)}.';
      _noteUntil = DateTime.now().add(const Duration(seconds: 30));
    } catch (e) {
      _streamOver = true;
      note = plainError('That microphone did not start, so nothing is recorded right now.', e,
          next: 'The app tries again by itself. You can also choose another microphone.');
    } finally {
      interrupted = false;
      _lastChunk = DateTime.now(); // give it time before trying again
      _switching = false;
      notifyListeners();
    }
  }

  /// Pick a mic (null = Auto). While recording, the recording carries on from the new one.
  Future<void> choose(String? id) async {
    chosen = id;
    notifyListeners();
    if (state == RecState.recording) {
      final problem = await _headsetOn();
      if (wanted?.id != activeId) await _switch(wanted, because: problem ?? 'Switched');
      Timer(const Duration(seconds: 3), releaseBluetooth); // a headset that is no longer recording
    } else {
      await releaseBluetooth();
    }
  }

  Future<void> pause() async {
    if (state != RecState.recording) return;
    state = RecState.paused; // first, so the recorder's own report of the pause is not an interruption
    interrupted = false;
    if (_switching) {
      await _switchRun; // it closes the microphone it was opening
    } else if (_closeToPause) {
      await _close();
    } else {
      await _rec.pause();
    }
    if (state != RecState.paused) return;
    trail?.add('paused', seconds: seconds);
    level = 0;
    meter.value = 0;
    note = 'Paused. Nothing is recorded until you press Resume.';
    notifyListeners();
  }

  Future<void> resume() async {
    if (state != RecState.paused || _resuming || _stopping) return;
    _mixer?.clear(); // nothing from the pause slips in
    _full = false;
    _resuming = true;
    final run = _restart();
    _switchRun = run;
    final failed = await run;
    _resuming = false;
    if (failed == null) return; // stopped meanwhile
    if (failed.isNotEmpty) {
      note = failed;
      notifyListeners();
      return;
    }
    state = RecState.recording;
    trail?.add('resumed', seconds: seconds);
    _lastSound = _lastChunk = DateTime.now();
    note = _recordingNote;
    notifyListeners();
  }

  /// The microphone back after a pause: '' when it is, null when Stop came first, else what went wrong.
  Future<String?> _restart() async {
    final session = _session;
    try {
      if (_streamOver) {
        await _close();
        await _open(wanted);
      } else {
        await _rec.resume();
      }
      if (!_stopping && session == _session) return '';
      await _close();
      return null;
    } catch (e) {
      return plainError('Could not start the microphone again.', e,
          next: 'Press Resume to try once more, or Stop to keep what is recorded.');
    }
  }

  /// Stop and close the file. Returns the meeting folder.
  Future<String?> stop() async {
    if (!busy || _stopping) return null;
    _stopping = true;
    _session++;
    _poll?.cancel();
    // A change of microphone under way sees _stopping and closes what it opened.
    await _switchRun?.timeout(const Duration(seconds: 5), onTimeout: () {});
    await _close();
    await _computerSub?.cancel();
    _computer?.stop();
    _computerSub = null;
    _computer = null;
    _mixer = null;
    trail?.add('stopped', seconds: seconds);
    trail = null;
    try {
      _wav?.close();
    } on FileSystemException {
      // Out of storage: the sound is in the file, and its header is at most a few seconds old.
    }
    final done = folder;
    if (done != null) {
      try {
        editMeetingMetadata(done, (metadata, save) {
          metadata['finished'] = true;
          metadata['seconds'] = _wav?.seconds ?? 0;
          save();
        });
      } catch (_) {}
    }
    WakelockPlus.disable().catchError((_) {});
    await StayRunning.release('record');
    state = RecState.idle;
    interrupted = false;
    await releaseBluetooth();
    level = 0;
    meter.value = 0;
    note = '';
    _wav = null;
    folder = null;
    _stopping = false;
    notifyListeners();
    return done;
  }

  /// Record a few seconds into memory for Test: (samples, error).
  Future<(List<double>, String?)> testMic({Duration length = const Duration(seconds: 5), void Function(double)? onLevel}) async {
    if (busy) return (<double>[], 'Stop the recording first.');
    if (!await _rec.hasPermission()) {
      return (<double>[], 'Meeting Recorder may not use the microphone. Allow it in the system settings, then test again.');
    }
    _testing = true;
    final problem = await _headsetOn();
    try {
      final (samples, error) = await _test(length, onLevel);
      return (samples, error ?? problem);
    } catch (e) {
      return (<double>[], plainError('The microphone did not start.', e, next: 'Connect it again or choose another one, then test again.'));
    } finally {
      _testing = false;
      // The test plays back next: the headset keeps its mic profile until that has finished.
      Timer(length + const Duration(milliseconds: 1500), releaseBluetooth);
    }
  }

  Future<(List<double>, String?)> _test(Duration length, void Function(double)? onLevel) async {
    final samples = <double>[];
    final done = Completer<void>();
    final stream = await _rec.startStream(_config(wanted));
    final sub = stream.listen((chunk) {
      final d = ByteData.sublistView(chunk);
      var s = 0.0;
      final n = chunk.length ~/ 2;
      for (var i = 0; i < n; i++) {
        final v = d.getInt16(i * 2, Endian.little) / 32768;
        samples.add(v);
        s += v * v;
      }
      final rms = n > 0 ? sqrt(s / n) : 0.0;
      onLevel?.call(((20 * log(max(rms, 1e-6)) / ln10 + 60) / 60).clamp(0.0, 1.0));
      if (samples.length >= length.inMilliseconds * 16 && !done.isCompleted) done.complete();
    });
    await done.future.timeout(length + const Duration(seconds: 3), onTimeout: () {});
    await sub.cancel();
    await _rec.stop();
    return (samples, null);
  }

  @override
  void dispose() {
    _poll?.cancel();
    _states?.cancel();
    meter.dispose();
    elapsed.dispose();
    _rec.dispose();
    super.dispose();
  }
}

typedef Recovered = ({String folder, double seconds});

/// Recordings cut short by a crash: fix the WAV header and mark them finished. Returns them, so the
/// window can say what happened. One written to a moment ago may be running in another window: it is
/// left alone, and the caller looks again a little later.
List<Recovered> recoverUnfinished(String notes, {String? except, Duration quiet = const Duration(seconds: 10)}) {
  final dir = Directory(notes);
  final found = <Recovered>[];
  if (!dir.existsSync()) return found;
  for (final d in dir.listSync().whereType<Directory>()) {
    if (d.path == except) continue;
    final meta = File(p.join(d.path, 'meeting.json'));
    final wav = File(p.join(d.path, 'audio.wav'));
    if (!meta.existsSync() || !wav.existsSync()) continue;
    try {
      if (readMeetingMetadata(d.path)['finished'] != false) continue;
      if (DateTime.now().difference(wav.lastModifiedSync()).abs() < quiet) continue;
      editMeetingMetadata(d.path, (j, save) {
        if (j['finished'] != false) return;
        final seconds = WavWriter.repair(wav.path);
        j['seconds'] = seconds;
        j['finished'] = true;
        j['interrupted'] = true;
        save();
        found.add((folder: d.path, seconds: seconds));
        RecordingLog(d.path).add('recovered at the next start', seconds: seconds);
      });
    } catch (_) {}
  }
  return found;
}

/// Test recordings as WAV bytes, for playing back.
Uint8List wavBytes(List<double> samples, {int rate = 16000}) {
  final out = BytesBuilder()..add(WavWriter.header(samples.length * 2, rate));
  final b = ByteData(samples.length * 2);
  for (var i = 0; i < samples.length; i++) {
    b.setInt16(i * 2, (samples[i] * 32767).round().clamp(-32768, 32767), Endian.little);
  }
  out.add(b.buffer.asUint8List());
  return out.toBytes();
}
