import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/data/update/update_service.dart';
import 'package:wordbook/domain/repositories/repositories.dart';
import 'package:wordbook/domain/update/update_manifest.dart';
import 'package:wordbook/domain/update/update_port.dart';

class _MemorySettings implements SettingsRepository {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<int> readInt(String key, {required int fallback}) async =>
      int.tryParse(values[key] ?? '') ?? fallback;

  @override
  Future<bool> readBool(String key, {required bool fallback}) async {
    final raw = values[key];
    if (raw == null) return fallback;
    return raw == '1' || raw.toLowerCase() == 'true';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _MemorySettings settings;
  final clock = FixedClock(DateTime(2026, 12, 17, 20));

  const manifestJson = {
    'schema': 1,
    'versionName': '0.3.0',
    'versionCode': 300,
    'minSupportedCode': 200,
    'url': 'https://example.com/app.apk',
    'size': 1024,
    'sha1': '0000000000000000000000000000000000000000',
    'notes': '1. 修复导入',
    'channel': 'official',
  };

  http.Response jsonResponse(Object body, [int status = 200]) =>
      http.Response.bytes(
        utf8.encode(jsonEncode(body)),
        status,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );

  HttpAppUpdater updaterWith(
    Future<http.Response> Function(http.Request request) handler,
  ) {
    return HttpAppUpdater(
      settings: settings,
      clock: clock,
      clientFactory: () => MockClient(handler),
      currentCode: 200,
    );
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('wordbook_update_');
    settings = _MemorySettings();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => tempDir.path,
        );
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('清单正常：返回可更新，并记录检查时间', () async {
    final updater = updaterWith((_) async => jsonResponse(manifestJson));
    final check = await updater.check();
    expect(check.hasUpdate, isTrue);
    expect(check.manifest!.versionCode, 300);
    expect(settings.values['update.last_check_at'], isNotNull);
    expect(await updater.lastCheckAt(), clock.now());
  });

  test('清单损坏：当作没有更新，不抛错', () async {
    final updater = updaterWith((_) async => http.Response('not json', 200));
    final check = await updater.check();
    expect(check.hasUpdate, isFalse);
  });

  test('HTTP 失败与网络异常都给出可读文案', () async {
    final bad = updaterWith((_) async => http.Response('oops', 503));
    await expectLater(
      bad.check(),
      throwsA(
        isA<UpdateFailure>().having(
          (e) => e.message,
          'message',
          contains('检查更新失败'),
        ),
      ),
    );

    final offline = updaterWith(
      (_) async => throw http.ClientException('Failed host lookup'),
    );
    await expectLater(
      offline.check(),
      throwsA(
        isA<UpdateFailure>().having((e) => e.isNetwork, 'isNetwork', isTrue),
      ),
    );
  });

  test('下载校验 sha1：通过则保留文件，不通过则删除', () async {
    final bytes = utf8.encode('fake apk content');
    final goodHash = sha1.convert(bytes).toString();
    final goodUpdater = updaterWith(
      (_) async => http.Response.bytes(
        bytes,
        200,
        headers: const {'content-type': 'application/octet-stream'},
      ),
    );

    final goodManifest = UpdateManifest.tryParse({
      ...manifestJson,
      'sha1': goodHash,
    })!;
    final path = await goodUpdater.download(goodManifest);
    expect(await File(path).exists(), isTrue);
    expect(p.basename(path), endsWith('.apk'));

    final badUpdater = updaterWith(
      (_) async => http.Response.bytes(
        bytes,
        200,
        headers: const {'content-type': 'application/octet-stream'},
      ),
    );
    final badManifest = UpdateManifest.tryParse({
      ...manifestJson,
      'sha1': 'a' * 40,
    })!;
    await expectLater(
      badUpdater.download(badManifest),
      throwsA(
        isA<UpdateFailure>().having(
          (e) => e.message,
          'message',
          contains('校验失败'),
        ),
      ),
    );
    final leftovers = Directory(
      p.join(tempDir.path, 'updates'),
    ).listSync().whereType<File>().toList();
    expect(leftovers, isEmpty);
  });

  test('提示频率落库：同一版本 24h 内不再提示', () async {
    final manifest = UpdateManifest.tryParse(manifestJson)!;
    final updater = updaterWith((_) async => jsonResponse(manifestJson));
    expect(await updater.shouldPrompt(manifest, forced: false), isTrue);
    await updater.rememberPrompt(manifest);
    expect(await updater.shouldPrompt(manifest, forced: false), isFalse);
    expect(await updater.shouldPrompt(manifest, forced: true), isTrue);
  });
}
