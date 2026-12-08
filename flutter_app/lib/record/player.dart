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

  /// Called before playing: puts the iPad's audio session in playback mode (Recorder.readyToPlay).
  Future<void> Function()? prepare;

  Future<bool> _init() async {
    final s = SoLoud.instance;
    if (s.isInitialized) return true;
    try {
      await s.init();
      return true;
    } catch (e) {
      error = 'Sound output is not available: $e';
      notifyListeners();
      return false;
    }
  }

  Future<void> load(String? file) async {
    if (file == path) return;
    await unload();
    path = file;
    error = null;
    if (file != null) await _open(file);
  }

  Future<void> _open(String file) async {
    if (!await _init() || path != file) return;
    try {
      final src = await SoLoud.instance.loadFile(file, mode: LoadMode.disk);
      if (path != file || _src != null) {
        await SoLoud.instance.disposeSource(src); // another meeting was opened meanwhile
        return;
      }
      _src = src;
      length = SoLoud.instance.getLength(src).inMilliseconds / 1000;
      error = null;
    } catch (e) {
      if (path == file) error = 'Could not open the recording: $e';
    }
    notifyListeners();
  }

  Future<void> unload() async {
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

  Future<void> playFrom(double seconds) async {
    final file = path;
    if (file == null) return;
    if (_src == null) await _open(file); // it did not open before: try again
    try {
      await prepare?.call();
    } catch (_) {} // play anyway: at worst the sound comes from the speaker
    if (_src == null || path != file) return;
    final s = SoLoud.instance;
    try {
      if (!_alive) _h = s.play(_src!, paused: true);
      s.seek(_h!, Duration(milliseconds: (seconds * 1000).round()));
      s.setPause(_h!, false);
      playing = true;
      position = seconds;
      error = null;
      _follow();
    } catch (e) {
      playing = false;
      error = 'Could not play the recording: $e';
    }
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
    unload();
    super.dispose();
  }
}
