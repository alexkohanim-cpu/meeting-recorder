// The recogniser's result read straight from the C library (SherpaOnnxGetOfflineStreamResult), so
// token times are the engine's float32 values, exactly what Python's sherpa_onnx gets. The Dart
// package's getResult goes through JSON, which rounds them (0.88 instead of 0.8799999952), and those
// micro-differences moved voice-print edges enough to change the speaker grouping.
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;

final class _Result extends Struct {
  external Pointer<Utf8> text;
  external Pointer<Float> timestamps;
  @Int32()
  external int count;
  external Pointer<Utf8> tokens;
  external Pointer<Pointer<Utf8>> tokensArr;
  external Pointer<Utf8> json;
  external Pointer<Utf8> lang;
  external Pointer<Utf8> emotion;
  external Pointer<Utf8> event;
  external Pointer<Float> durations;
  external Pointer<Float> ysLogProbs; // per token, as Python's result.ys_log_probs (sherpa-onnx 2.0.3 c-api.h)
  // (further fields are not read)
}

typedef _GetC = Pointer<_Result> Function(Pointer<Void>);
typedef _FreeC = Void Function(Pointer<_Result>);
typedef _FreeD = void Function(Pointer<_Result>);

class ExactResults {
  ExactResults._(this._get, this._free);
  final _GetC _get;
  final _FreeD _free;

  static ExactResults? _instance;
  static bool _tried = false;

  /// null when the library cannot be opened this way (then the JSON route is used).
  static ExactResults? open() {
    if (_tried) return _instance;
    _tried = true;
    try {
      final lib = _library();
      _instance = ExactResults._(
        lib.lookupFunction<Pointer<_Result> Function(Pointer<Void>), _GetC>('SherpaOnnxGetOfflineStreamResult'),
        lib.lookupFunction<_FreeC, _FreeD>('SherpaOnnxDestroyOfflineRecognizerResult'),
      );
    } catch (_) {
      _instance = null;
    }
    return _instance;
  }

  static DynamicLibrary _library() {
    if (Platform.isIOS || Platform.isMacOS) {
      try {
        final p = DynamicLibrary.process();
        p.lookup('SherpaOnnxGetOfflineStreamResult');
        return p;
      } catch (_) {}
    }
    final name = Platform.isWindows
        ? 'sherpa-onnx-c-api.dll'
        : Platform.isMacOS
            ? 'libsherpa-onnx-c-api.dylib'
            : 'libsherpa-onnx-c-api.so';
    try {
      return DynamicLibrary.open(name); // a Flutter app's bundle
    } catch (_) {
      final dir = so.resolveSherpaOnnxPathSync(); // `dart run` tools: the package's copy
      return DynamicLibrary.open('$dir${Platform.pathSeparator}$name');
    }
  }

  /// (tokens, times, log-probabilities) of a decoded stream.
  (List<String>, List<double>, List<double>) read(so.OfflineStream stream) {
    final r = _get(stream.ptr.cast<Void>());
    try {
      final n = r.ref.count;
      final tokens = <String>[];
      final times = <double>[];
      final lps = <double>[];
      final arr = r.ref.tokensArr, ts = r.ref.timestamps, lp = r.ref.ysLogProbs;
      for (var i = 0; i < n; i++) {
        tokens.add(arr == nullptr ? '' : arr[i].toDartString());
        times.add(ts == nullptr ? 0.0 : ts[i]);
        lps.add(lp == nullptr ? 0.0 : lp[i]);
      }
      return (tokens, times, lps);
    } finally {
      _free(r);
    }
  }
}
