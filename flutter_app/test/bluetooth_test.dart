import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/record/bluetooth.dart';

/// A pretend PipeWire with one laptop card and one headset playing music (a2dp-sink), whose mic
/// source appears once it is switched to a headset profile.
class FakePactl {
  String headsetProfile = 'a2dp-sink';
  bool micAppears = true;
  final calls = <List<String>>[];

  Future<String?> call(List<String> args) async {
    calls.add(args);
    if (args.join(' ') == '-f json list cards') {
      return jsonEncode([
        {'name': 'alsa_card.pci-0000_00_1f.3', 'active_profile': 'HiFi', 'profiles': {'HiFi': {}, 'off': {}}},
        {
          'name': 'bluez_card.AC_80_0A_11_22_33',
          'active_profile': headsetProfile,
          'properties': {'device.description': 'WH-1000XM4'},
          'profiles': {'a2dp-sink': {'available': 'yes'}, 'headset-head-unit': {'available': 'yes'}, 'off': {}},
        },
      ]);
    }
    if (args.first == 'set-card-profile') {
      headsetProfile = args[2];
      return '';
    }
    if (args.join(' ') == 'list short sources') {
      return [
        '50\talsa_output.pci.HiFi__Speaker__sink.monitor\tPipeWire\ts32le 2ch 48000Hz\tSUSPENDED',
        '51\talsa_input.pci.HiFi__Mic1__source\tPipeWire\ts32le 2ch 48000Hz\tSUSPENDED',
        if (micAppears && headsetProfile.startsWith('headset'))
          '80\tbluez_input.AC_80_0A_11_22_33.0\tPipeWire\ts16le 1ch 16000Hz\tSUSPENDED',
      ].join('\n');
    }
    return null;
  }
}

void main() {
  test('a headset playing music is offered by name; one with its mic on is not', () async {
    final fake = FakePactl();
    final bt = Bluetooth(pactl: fake.call);
    final hs = await bt.headsets();
    expect(hs.map((h) => (h.card, h.label, h.id)),
        [('bluez_card.AC_80_0A_11_22_33', 'WH-1000XM4 mic (Bluetooth headset)', 'bt:bluez_card.AC_80_0A_11_22_33')]);
    fake.headsetProfile = 'headset-head-unit';
    expect(await bt.headsets(), isEmpty);
  });

  test('micOn switches to the headset profile and returns its mic and the music profile', () async {
    final fake = FakePactl();
    final bt = Bluetooth(pactl: fake.call);
    final (mic, before) = await bt.micOn('bluez_card.AC_80_0A_11_22_33');
    expect(mic, 'bluez_input.AC_80_0A_11_22_33.0');
    expect(before, 'a2dp-sink');
    expect(fake.calls, anyElement(equals(['set-card-profile', 'bluez_card.AC_80_0A_11_22_33', 'headset-head-unit'])));
  });

  test('when the mic never appears, the music profile comes back and the reason is given', () async {
    final fake = FakePactl()..micAppears = false;
    final bt = Bluetooth(pactl: fake.call, wait: const Duration(milliseconds: 600));
    await expectLater(bt.micOn('bluez_card.AC_80_0A_11_22_33'),
        throwsA(isA<StateError>().having((e) => e.message, 'message', "the headset's microphone did not turn on")));
    expect(fake.headsetProfile, 'a2dp-sink');
  });

  test('sources leaves out monitors', () async {
    expect(await Bluetooth(pactl: FakePactl().call).sources(), ['alsa_input.pci.HiFi__Mic1__source']);
  });
}
