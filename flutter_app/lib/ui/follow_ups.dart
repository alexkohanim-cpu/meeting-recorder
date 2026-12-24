import 'package:material_ui/material_ui.dart';

import '../engine/library.dart';

/// Every meeting's follow-ups in one place: what is open, whose it is, when it is due.
/// [openMeeting] opens a meeting, at a time in seconds when there is a source.
Future<void> showFollowUps(
  BuildContext context, {
  required List<Meeting> Function() meetings,
  required Future<void> Function() onChanged,
  required void Function(Meeting meeting, double? seconds) openMeeting,
}) async {}
