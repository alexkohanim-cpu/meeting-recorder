import 'dart:convert';
import 'dart:io';
import 'package:meeting_recorder/engine/audio.dart';

void main(List<String> a) => File(a[1]).writeAsStringSync(jsonEncode([for (final (s, _) in cuts(readWav(a[0]).samples)) s]));
