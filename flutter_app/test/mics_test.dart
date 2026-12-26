// What the list of microphones calls the built-in one.
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/mics.dart';

void main() {
  test('a phone or tablet is not called a computer', () {
    for (final name in ['iPhone Microphone', 'iPad Microphone', 'Built-in Microphone']) {
      expect(micLabel('1', name, mobile: true), 'Built-in mic');
      expect(micLabel('1', name, mobile: false), 'Built-in mic (this computer)');
    }
  });
}
