import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/ui/background.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  const channel = BackgroundWork.channel;
  var accepted = true;
  setUp(() {
    calls.clear();
    accepted = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'begin' ? (accepted ? 'ok' : 'refused') : null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> expire(String key) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('expired', key)),
      (_) {},
    );
  }

  test(
    'expiration stops only its own job and native completion is not repeated',
    () async {
      final ready = Completer<void>();
      final first = BackgroundWork.run('One', '', (work) async {
        ready.complete();
        await work.stop!;
        work.progress(.8, 'late');
        return 'expired';
      }, useIOS: true);
      await ready.future;
      final key = calls.single.arguments['id'] as String;
      await BackgroundWork.run('Two', '', (work) async {
        await expire(key);
        await expire(key);
        expect(await first, 'expired');
        work.progress(.5, 'working');
        return null;
      }, useIOS: true);
      expect(calls.map((c) => c.method), ['begin', 'begin', 'progress', 'end']);
      expect(calls.last.arguments, {
        'id': calls[1].arguments['id'],
        'success': true,
      });
      expect(calls[2].arguments['id'], isNot(key));
    },
  );

  test('exception reports failure once and refusal keeps foreground work available', () async {
    expect(
      await BackgroundWork.run(
        'One',
        '',
        (_) async => throw StateError('broken'),
        useIOS: true,
      ),
      isNotNull,
    );
    expect(calls.last.arguments['success'], false);
    accepted = false;
    await BackgroundWork.run('Two', '', (work) async {
      expect(work.stop, isNull);
      return null;
    }, useIOS: true);
    expect(calls.map((c) => c.method), ['begin', 'end', 'begin']);
  });
}
