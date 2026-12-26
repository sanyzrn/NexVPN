import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/engine/android_tunnel_engine.dart';
import 'package:nexvpn/engine/windows_tunnel_engine.dart';
import 'package:nexvpn/core/domain/app_error.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Android denies notifications independently and confirms only the requested transaction', () async {
    const channel = MethodChannel('com.nexvpn/tunnel');
    const events = MethodChannel('com.nexvpn/tunnel_events');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final decisions = <bool>[];
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'notification':
          expect(call.arguments['location'], 'Germany · Frankfurt');
          throw PlatformException(code: 'denied');
        case 'reload':
          return '{"ok":true,"status":"ok","reload_id":"12"}';
        case 'finishReload':
          expect(call.arguments['id'], '12');
          decisions.add(call.arguments['accept'] as bool);
          return decisions.last ? '{"ok":true,"status":"ok"}' : '{"ok":false}';
        case 'probe':
          expect(call.arguments.containsKey('probeConfig'), isFalse);
          return {'ok': true, 'status': 'ok'};
        default:
          return null;
      }
    });
    final engine = AndroidTunnelEngine();
    addTearDown(() async {
      await engine.dispose();
      messenger.setMockMethodCallHandler(events, null);
      messenger.setMockMethodCallHandler(channel, null);
    });
    await engine.start('config');
    await engine.updateNotification('Connected', 'Germany · Frankfurt');
    expect((await engine.probe()).ok, isTrue);
    for (final accept in [false, true]) {
      expect((await engine.reload('next', shouldCommit: () => accept)).ok, accept);
    }
    expect(decisions, [false, true]);
    await engine.stop();
    expect((await engine.probe()).ok, isFalse);
  });

  test('Windows stop invalidates start before core launch', () async {
    final engine = WindowsTunnelEngine();
    final pending = engine.start('unused');
    await engine.stop();
    await expectLater(
      pending,
      throwsA(isA<AppError>().having((e) => e.code, 'code', AppErrorCode.coreStartFailed)),
    );
    await engine.dispose();
  });
}
