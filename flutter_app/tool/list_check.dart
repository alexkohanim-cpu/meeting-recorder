// ignore_for_file: avoid_print
import 'dart:io';
import 'package:meeting_recorder/engine/library.dart';

void main(List<String> a) {
  final ms = scanLibrary(a[0]);
  print(ms.length);
  File(a[1]).writeAsStringSync(ms.map((m) => m.id).join('\n'));
}
