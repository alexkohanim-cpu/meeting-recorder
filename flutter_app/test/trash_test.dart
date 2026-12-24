import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/ui/meeting_view.dart';

void main() {
  test('a folder name with a straight or curly apostrophe stays one text', () {
    expect(powerShellText(r"D:\Sam's notes"), r"'D:\Sam''s notes'");
    expect(powerShellText('Sam\u2019s'), "'Sam\u2019\u2019s'");
  });

  test('PowerShell reads it back unchanged', () async {
    const path = "C:\\Sam's, Riley\u2019s and \u2018Casey\u201As\u201B \$(1+1)";
    final r = await Process.run('powershell', [
      '-NoProfile',
      '-Command',
      '[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(${powerShellText(path)}))',
    ]);
    expect(utf8.decode(base64Decode('${r.stdout}'.trim())), path);
  }, skip: !Platform.isWindows, timeout: const Timeout(Duration(minutes: 2)));
}
