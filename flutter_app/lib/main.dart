import 'package:material_ui/material_ui.dart';
import 'ui/home.dart';

void main() => runApp(const MeetingRecorderApp());

class MeetingRecorderApp extends StatelessWidget {
  const MeetingRecorderApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF1F5FA6);
    return MaterialApp(
      title: 'Meeting Recorder',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: seed, useMaterial3: true),
      darkTheme: ThemeData(colorSchemeSeed: seed, useMaterial3: true, brightness: Brightness.dark),
      home: const HomePage(),
    );
  }
}
