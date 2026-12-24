import 'package:material_ui/material_ui.dart';
import 'ui/home.dart';
import 'ui/theme.dart';

void main() => runApp(const MeetingRecorderApp());

class MeetingRecorderApp extends StatelessWidget {
  const MeetingRecorderApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Meeting Recorder',
    debugShowCheckedModeBanner: false,
    theme: appTheme(Brightness.light),
    darkTheme: appTheme(Brightness.dark),
    home: const HomePage(),
  );
}
