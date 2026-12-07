import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/sync/voice_sync.dart';
import 'package:path/path.dart' as p;

void main() {
  test('a Google account used only for meetings does not select a voice-sync provider', () {
    final dir = Directory.systemTemp.createTempSync('synthetic-voice-sync-choice-');
    addTearDown(() => dir.deleteSync(recursive: true));
    const existing = 'synthetic-existing-user';
    const meetingOnly = 'synthetic-meeting-only-user';

    expect(savedVoiceProvider(dir, googleEmail: meetingOnly), isNull);
    File(p.join(dir.path, 'google-$existing.json')).writeAsStringSync('{}');
    expect(savedVoiceProvider(dir, googleEmail: meetingOnly), isNull);
    expect(savedVoiceProvider(dir, googleEmail: existing), CloudProvider.google);
    File(p.join(dir.path, 'provider')).writeAsStringSync('onedrive');
    expect(savedVoiceProvider(dir, googleEmail: existing), CloudProvider.onedrive);
    File(p.join(dir.path, 'provider')).writeAsStringSync('google');
    expect(savedVoiceProvider(dir, googleEmail: meetingOnly), CloudProvider.google);
    File(p.join(dir.path, 'provider')).writeAsStringSync('off');
    expect(savedVoiceProvider(dir, googleEmail: existing), isNull);
  });
}
