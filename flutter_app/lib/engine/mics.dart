// Which microphone Auto records, and what the list calls each one (capture.mic_kind, mic_label,
// best_microphone).
import 'dart:io' show Platform;
import 'dart:math' show sqrt;

enum MicKind { usb, bluetooth, builtin, jack, other }

MicKind micKind(String id, String name) {
  final text = '$id $name'.toLowerCase();
  if (text.contains('usb')) return MicKind.usb;
  if (['bluez', 'bluetooth', 'airpods', 'hands-free', 'handsfree'].any(text.contains)) return MicKind.bluetooth;
  if (['digital microphone', 'microphone array', 'internal microphone', 'built-in microphone', 'macbook', 'ipad microphone', 'iphone microphone']
          .any(text.contains) ||
      id.endsWith('_6__source')) {
    return MicKind.builtin;
  }
  if (['headphones stereo microphone', 'headset microphone', 'headphone mic', 'external microphone', 'mic jack', 'front mic', 'rear mic']
      .any(text.contains)) {
    return MicKind.jack;
  }
  return MicKind.other;
}

String micLabel(String id, String name, {bool? mobile}) {
  switch (micKind(id, name)) {
    case MicKind.builtin:
      return (mobile ?? (Platform.isIOS || Platform.isAndroid)) ? 'Built-in mic' : 'Built-in mic (this computer)';
    case MicKind.jack:
      return 'Headset jack (silent unless one is plugged in)';
    case MicKind.bluetooth:
      return '$name (Bluetooth headset)';
    case MicKind.usb:
      return '$name (USB)';
    case MicKind.other:
      return name;
  }
}

/// Auto: a USB mic, else the built-in one, else another, else a Bluetooth headset (it mostly hears
/// whoever wears it), never the empty headset jack unless nothing else exists.
T? bestMic<T>(List<T> mics, String Function(T) id, String Function(T) name) {
  for (final wanted in [MicKind.usb, MicKind.builtin, MicKind.other, MicKind.bluetooth]) {
    for (final m in mics) {
      if (micKind(id(m), name(m)) == wanted) return m;
    }
  }
  return mics.isEmpty ? null : mics.first;
}

/// capture.judge_level: (ok, sentence) about a short test recording of someone talking.
(bool, String) judgeLevel(List<double> audio, {int rate = 16000}) {
  if (audio.length < rate ~/ 2) return (false, 'Too short to judge. Test again and talk for the whole few seconds.');
  const block = 3200;
  final n = audio.length ~/ block;
  final rms = <double>[];
  for (var i = 0; i < (n == 0 ? 1 : n); i++) {
    final end = n == 0 ? audio.length : (i + 1) * block;
    var s = 0.0;
    for (var k = i * block; k < end; k++) {
      s += audio[k] * audio[k];
    }
    rms.add(sqrt(s / (end - i * block)));
  }
  rms.sort();
  final pos = 0.9 * (rms.length - 1), lo = pos.floor(), hi = lo + 1 < rms.length ? lo + 1 : lo;
  final loud = rms[lo] + (rms[hi] - rms[lo]) * (pos - lo);
  final clipped = audio.where((v) => v.abs() > 0.99).length / audio.length;
  if (loud < 0.004) return (false, 'Nothing heard: this microphone records silence. Pick another one.');
  if (clipped > 0.002) {
    return (false, 'Too loud: the sound is distorting. Move the microphone further away or lower its input volume in the sound settings.');
  }
  if (loud < 0.02) {
    return (false, 'Very quiet. Fine for whoever sits closest, but others may be lost: put the microphone in the middle of the table, or pick another one.');
  }
  return (true, 'Good level.');
}
