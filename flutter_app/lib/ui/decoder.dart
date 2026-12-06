// The system's own audio decoder, for computers without ffmpeg: AVFoundation on macOS and the iPad
// (Runner/AudioDecode.swift), Media Foundation on Windows (runner/audio_decode.cpp), MediaCodec on
// Android (AudioDecode.kt). Linux uses ffmpeg or GStreamer directly (engine/import.dart).
import 'package:flutter/services.dart';

const _ch = MethodChannel('meeting_recorder/decode');

/// Raw 16 kHz mono 16-bit little-endian samples of [source], written to [rawOut].
Future<void> systemDecode(String source, String rawOut) async {
  try {
    await _ch.invokeMethod<void>('decode', {'source': source, 'out': rawOut});
  } on PlatformException catch (e) {
    throw StateError(e.message ?? 'The system could not read the recording.');
  } on MissingPluginException {
    throw StateError('This build has no audio decoder.');
  }
}
