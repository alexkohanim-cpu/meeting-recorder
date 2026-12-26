// A Bluetooth headset's microphone on Linux (capture.bluetooth_headsets, headset_mic_on): while a
// headset plays music (A2DP) its mic is off and missing from the list. The list offers it as "use its
// mic"; choosing it switches the headset to its headset profile (HFP) just for a test or a recording,
// and the music profile comes back afterwards. Windows and macOS switch profiles by themselves.
import 'dart:convert';
import 'dart:io';

const headsetProfiles = [
  'headset-head-unit-msbc', 'headset-head-unit', 'headset-head-unit-cvsd', 'headset_head_unit', 'handsfree_head_unit'
];

/// Runs pactl with [args]; its output, or null when it fails.
typedef Pactl = Future<String?> Function(List<String> args);

Future<String?> _pactl(List<String> args) async {
  try {
    final r = await Process.run('pactl', args).timeout(const Duration(seconds: 5));
    return r.exitCode == 0 ? '${r.stdout}' : null;
  } catch (_) {
    return null;
  }
}

class Headset {
  Headset(this.card, this.name);
  final String card; // bluez_card.XX_XX_XX_XX_XX_XX
  final String name;
  String get address => card.split('.').skip(1).join('.');
  String get id => 'bt:$card'; // its entry in the microphone list
  String get label => '$name mic (Bluetooth headset)';
}

class Bluetooth {
  Bluetooth({Pactl? pactl, this.wait = const Duration(seconds: 6)}) : _run = pactl ?? standard;

  /// What runs pactl when nothing else is given. Tests put their own here (test/flutter_test_config.dart).
  static Pactl standard = _pactl;
  final Pactl _run;
  final Duration wait;

  static bool get supported => Platform.isLinux;

  Future<List<Map<String, dynamic>>> cards() async {
    if (!supported && _run == _pactl) return [];
    try {
      return [for (final c in jsonDecode(await _run(['-f', 'json', 'list', 'cards']) ?? '[]') as List) Map<String, dynamic>.from(c as Map)];
    } catch (_) {
      return [];
    }
  }

  /// Connected headsets whose mic is off (they are playing music).
  Future<List<Headset>> headsets() async {
    final out = <Headset>[];
    for (final c in await cards()) {
      final name = '${c['name'] ?? ''}';
      if (!name.startsWith('bluez_card.')) continue;
      if (headsetProfiles.contains(c['active_profile'])) continue; // its mic is on and listed already
      final profiles = Map<String, dynamic>.from((c['profiles'] as Map?) ?? {});
      final usable = headsetProfiles.any((p) => profiles.containsKey(p) && (profiles[p] is! Map || (profiles[p] as Map)['available'] != 'no'));
      if (!usable) continue;
      final props = Map<String, dynamic>.from((c['properties'] as Map?) ?? {});
      out.add(Headset(name, '${props['device.description'] ?? name}'));
    }
    return out;
  }

  Future<String?> profile(String card) async =>
      (await cards()).where((c) => c['name'] == card).map((c) => c['active_profile'] as String?).firstOrNull;

  Future<void> setProfile(String card, String profile) => _run(['set-card-profile', card, profile]);

  /// The microphone sources by name (pactl list short sources), monitors left out.
  Future<List<String>> sources() async {
    final text = await _run(['list', 'short', 'sources']) ?? '';
    return [
      for (final line in const LineSplitter().convert(text))
        if (line.split('\t').length > 1 && !line.split('\t')[1].endsWith('.monitor')) line.split('\t')[1]
    ];
  }

  /// capture.headset_mic_on: switch [card] to its headset profile and wait for its mic. Returns
  /// (mic id, profile to give back). Throws a StateError with the reason when it does not turn on.
  Future<(String, String?)> micOn(String card) async {
    final before = await profile(card);
    final c = (await cards()).where((c) => c['name'] == card).firstOrNull;
    final profiles = Map<String, dynamic>.from((c?['profiles'] as Map?) ?? {});
    final target = headsetProfiles.where(profiles.containsKey).firstOrNull;
    if (target == null) throw StateError('this headset has no microphone profile');
    await setProfile(card, target);
    final address = card.split('.').skip(1).join('.');
    final deadline = DateTime.now().add(wait);
    while (DateTime.now().isBefore(deadline)) {
      for (final id in await sources()) {
        if (id.startsWith('bluez_input.') && id.contains(address)) return (id, before);
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (before != null) await setProfile(card, before);
    throw StateError("the headset's microphone did not turn on");
  }
}
