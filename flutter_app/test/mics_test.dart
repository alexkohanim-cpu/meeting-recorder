// Which microphone Auto picks (capture.mic_kind; tests/test_mic_kind.py checks the same names).
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/mics.dart';

void main() {
  test('names decide when the system gives no type (Linux, Python)', () {
    const cases = {
      ('alsa_input.usb-_Jabra_Link_390_0000-00.mono-fallback', 'Jabra Link 390 Mono'): MicKind.usb,
      ('{0.0.1.00000000}.{guid-1}', 'Microphone (Jabra Link 390)'): MicKind.usb,
      ('{0.0.1.00000000}.{guid-2}', 'Echo Cancelling Speakerphone (Jabra Speak2 75)'): MicKind.usb,
      ('{0.0.1.00000000}.{guid-3}', 'Microphone Array (Realtek(R) Audio)'): MicKind.builtin,
      ('{0.0.1.00000000}.{guid-4}', 'Headset Microphone (Realtek(R) Audio)'): MicKind.jack,
      ('bluez_input.00_11_22_33_44_55.0', 'Jabra Speak2 75'): MicKind.bluetooth,
      ('{0.0.1.00000000}.{guid-5}', 'Microphone (Some Webcam)'): MicKind.other,
    };
    cases.forEach((k, kind) => expect(micKind(k.$1, k.$2), kind, reason: k.$2));
  });

  test('the system type wins over the name', () {
    expect(micKind('{guid-5}', 'Microphone (Some Webcam)', 'usb'), MicKind.usb);
    expect(micKind('{guid-6}', 'Jabra Speak2 75', 'bluetoothSco'), MicKind.bluetooth);
    expect(micKind('{guid-3}', 'Microphone Array (Realtek(R) Audio)', 'builtIn'), MicKind.builtin);
    expect(micKind('{guid-4}', 'Headset Microphone (Realtek(R) Audio)', 'builtIn'), MicKind.jack);
    expect(micKind('AppleUSBAudioEngine:x', 'MacBook Pro Microphone', 'builtIn'), MicKind.builtin);
    expect(micKind('{guid-7}', 'Microphone (Some Dock)', 'unknown'), MicKind.other);
  });

  test('Auto takes the speakerphone over the laptop mic', () {
    final mics = [
      ('{guid-3}', 'Microphone Array (Realtek(R) Audio)', 'builtIn'),
      ('{guid-1}', 'Microphone (Jabra Link 390)', 'usb'),
    ];
    expect(bestMic(mics, (m) => m.$1, (m) => m.$2, (m) => m.$3)?.$1, '{guid-1}');
    expect(bestMic(mics, (m) => m.$1, (m) => m.$2)?.$1, '{guid-1}'); // by name alone too
  });

  test('a phone or tablet is not called a computer', () {
    for (final name in ['iPhone Microphone', 'iPad Microphone', 'Built-in Microphone']) {
      expect(micLabel('1', name, mobile: true), 'Built-in mic');
      expect(micLabel('1', name, mobile: false), 'Built-in mic (this computer)');
    }
  });
}
