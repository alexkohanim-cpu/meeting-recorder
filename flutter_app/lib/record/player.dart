// Playback for every platform (SoLoud: its own audio engine, nothing to install).
import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:material_ui/material_ui.dart' show ChangeNotifier, debugPrint;

class Player extends ChangeNotifier {
  AudioSource? _src;
  SoundHandle? _h;
  String? path;
  double length = 0;
  double position = 0;
  bool playing = false;

  /// How fast recordings play, kept from one meeting to the next while the app is open.
  double speed = 1;
  static const speeds = [1.0, 1.25, 1.5, 1.75, 2.0];
  String? error;
  Timer? _timer;
  Future<void> _loading = Future.value();
  bool _disposed = false;

  /// Replaced in tests: they must not open the sound device of the computer they run on.
  static Future<void> Function() startSound = SoLoud.instance.init;

  /// Called before playing: an iPad's sound goes from recording to playback (Recorder.readyToPlay).
  Future<void> Function()? prepare;

  Future<bool> _init() async {
    if (SoLoud.instance.isInitialized) return true;
    try {
      await startSound();
      return true;
    } catch (e) {
      debugPrint('No sound output: $e');
      error = 'There is no sound output right now. Connect speakers or headphones, then press Play.';
      if (!_disposed) notifyListeners();
      return false;
    }
  }

  Future<void> load(String? file) {
    // Selecting an evidence link may open a different meeting while its audio
    // is still loading. Finish each unload/load before starting the next one.
    final pending = _loading.then((_) => _load(file));
    _loading = pending.catchError((Object _) {});
    return pending;
  }

  Future<void> _load(String? file) async {
    if (_disposed) return;
    if (file == path && (file == null || _src != null)) return; // else try again: the sound may be back
    await _unload();
    path = file;
    if (file == null || !await _init() || _disposed) return;
    try {
      _src = await SoLoud.instance.loadFile(file, mode: LoadMode.disk);
      length = SoLoud.instance.getLength(_src!).inMilliseconds / 1000;
      _keepPitch();
      error = null;
    } catch (e) {
      debugPrint('Recording not opened: ${e.runtimeType}');
      error = 'This recording could not be opened. The file may be damaged, or still copying from another device. '
          'The transcript and notes are still here.';
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> unload() => load(null);

  Future<void> _unload() async {
    _timer?.cancel();
    final s = SoLoud.instance;
    if (_h != null && s.isInitialized) await s.stop(_h!);
    if (_src != null && s.isInitialized) await s.disposeSource(_src!);
    _h = null;
    _src = null;
    path = null;
    playing = false;
    position = 0;
    length = 0;
  }

  bool get _alive => _h != null && SoLoud.instance.getIsValidVoiceHandle(_h!);

  /// Opens what is not open yet. What failed is tried again: headphones may be plugged in by now.
  Future<bool> _open() async {
    await _loading; // Play was pressed while it was opening
    if (_src == null && path != null) await load(path);
    return _src != null && !_disposed;
  }

  Future<void> playFrom(double seconds) async {
    if (_disposed || _src == null && !await _open()) return;
    final ready = prepare, source = _src;
    if (ready != null) {
      try {
        await ready();
      } catch (_) {} // play anyway: at worst the sound comes from the device's own speaker
      if (_disposed || _src != source) return; // closed, or another meeting was opened meanwhile
    }
    final s = SoLoud.instance;
    if (!_alive) {
      _h = s.play(_src!, paused: true);
      if (speed != 1) _applySpeed(_h!);
    }
    s.seek(_h!, Duration(milliseconds: (seconds * 1000).round()));
    s.setPause(_h!, false);
    playing = true;
    position = seconds;
    _follow();
    notifyListeners();
  }

  Future<void> toggle() async {
    if (playing && _alive) {
      SoLoud.instance.setPause(_h!, true);
      playing = false;
      _timer?.cancel();
      notifyListeners();
    } else {
      await playFrom(position >= length - 0.2 ? 0 : position);
    }
  }

  /// Play faster or slower with the voice at its own pitch. The engine gives a filter only to sounds
  /// started after it was switched on, so what is playing starts again where it was.
  Future<void> setSpeed(double value) async {
    if (value == speed) return;
    speed = value;
    if (_src != null) {
      final resume = playing && _alive;
      final old = _h;
      _h = null;
      _timer?.cancel();
      playing = false;
      if (old != null && SoLoud.instance.getIsValidVoiceHandle(old)) await SoLoud.instance.stop(old);
      _keepPitch();
      if (resume && _h == null) await playFrom(position);
    }
    if (!_disposed) notifyListeners();
  }

  void _keepPitch() {
    try {
      final filter = _src!.filters.pitchShiftFilter;
      if (filter.isActive == (speed != 1)) return;
      speed == 1 ? filter.deactivate() : filter.activate();
    } catch (_) {} // without it the voice plays faster and higher, which is still usable
  }

  void _applySpeed(SoundHandle handle) {
    try {
      _src!.filters.pitchShiftFilter.timeStretch(handle, speed);
    } catch (_) {
      SoLoud.instance.setRelativePlaySpeed(handle, speed);
    }
  }

  void seek(double seconds) {
    position = seconds;
    if (_alive) SoLoud.instance.seek(_h!, Duration(milliseconds: (seconds * 1000).round()));
    notifyListeners();
  }

  void _follow() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!_alive) {
        playing = false;
        _timer?.cancel();
      } else {
        position = SoLoud.instance.getPosition(_h!).inMilliseconds / 1000;
      }
      notifyListeners();
    });
  }

  /// A test recording, played once from memory.
  Future<void> playBytes(Uint8List wav) async {
    if (!await _init()) return;
    final src = await SoLoud.instance.loadMem('mic-test.wav', wav);
    SoLoud.instance.play(src);
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel(); // a tick may be due before the unload below gets its turn
    unawaited(_loading.then((_) => _unload()));
    super.dispose();
  }
}
