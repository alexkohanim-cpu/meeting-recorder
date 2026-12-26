// Runs around every test file.
import 'dart:async';
import 'package:meeting_recorder/record/bluetooth.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // No test asks this computer's sound server: a slow answer would still be on its way when a test ends.
  Bluetooth.standard = (_) async => '[]';
  await testMain();
}
