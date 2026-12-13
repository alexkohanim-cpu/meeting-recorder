// Playback for every platform (SoLoud: its own audio engine, nothing to install).
import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:material_ui/material_ui.dart' show ChangeNotifier;

class Player extends ChangeNotifier {
  AudioSource? _src;
  SoundHandle? _h;
  String? path;
  double length = 0;
  double position = 0;
  bool playing = false;
  String? error;
  Timer? _timer;
  double? _previewEnd;
  Future<void> _loading = Future.value();
  bool _disposed = false;

  Future<bool> _init() async {
    final s = SoLoud.instance;
    if (s.isInitialized) return true;
    try {
      await s.init();
      return true;
    } catch (e) {
      error = 'Sound output is not available: $e';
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
    if (file == path) return;
    await _unload();
    path = file;
    if (file == null || !await _init() || _disposed) return;
    try {
      _src = await SoLoud.instance.loadFile(file, mode: LoadMode.disk);
      length = SoLoud.instance.getLength(_src!).inMilliseconds / 1000;
      error = null;
    } catch (e) {
      error = 'Could not open the recording: $e';
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> unload() => load(null);

  Future<void> _unload() async {
    _timer?.cancel();
    _previewEnd = null;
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

  Future<void> playFrom(double seconds) => _playFrom(seconds);

  Future<void> playPreview(double start, double end) =>
      _playFrom(start, previewEnd: end > start ? end : null);

  Future<void> _playFrom(double seconds, {double? previewEnd}) async {
    if (_src == null) return;
    _previewEnd = previewEnd;
    final s = SoLoud.instance;
    if (!_alive) _h = s.play(_src!, paused: true);
    s.seek(_h!, Duration(milliseconds: (seconds * 1000).round()));
    s.setPause(_h!, false);
    playing = true;
    position = seconds;
    _follow();
    notifyListeners();
  }

  Future<void> toggle() async {
    if (_src == null) return;
    if (playing && _alive) {
      pause();
    } else {
      await playFrom(position >= length - 0.2 ? 0 : position);
    }
  }

  void pause() {
    if (!playing) return;
    if (_alive) SoLoud.instance.setPause(_h!, true);
    playing = false;
    _previewEnd = null;
    _timer?.cancel();
    notifyListeners();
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
        final end = _previewEnd;
        if (end != null && position >= end) {
          pause();
          return;
        }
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
    unawaited(_loading.then((_) => _unload()));
    super.dispose();
  }
}
