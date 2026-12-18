import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/platform/reminder/launch_target.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('wordbook/platform');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('冷启动目标只消费一次', () async {
    var served = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'consumeOpenTarget') return null;
      if (served) return null;
      served = true;
      return 'plan';
    });

    expect(await LaunchTarget.consume(), 'plan');
    expect(await LaunchTarget.consume(), isNull);
  });

  test('原生在前台推 openTarget 时能收到 plan', () async {
    final targets = <String>[];
    LaunchTarget.listen(targets.add);
    await messenger.handlePlatformMessage(
      'wordbook/platform',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('openTarget', 'plan'),
      ),
      (_) {},
    );
    expect(targets, ['plan']);
    LaunchTarget.stopListening();
  });
}
