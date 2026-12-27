import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/data/update/download_checkpoint_store.dart';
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

  test('下载校验 sha1：通过则保留文件，不通过则删包报错', () async {
    final bytes = utf8.encode('fake apk content');
    final goodHash = sha1.convert(bytes).toString();
    final goodUpdater = updaterWith((_) async => http.Response.bytes(bytes, 200));
    final goodPackage = UpdatePackage(
      url: 'https://example.com/app.apk',
      size: bytes.length,
      sha1: goodHash,
    );
    final outcome = await goodUpdater.download(goodPackage, isPaused: () => false);
    expect(outcome.paused, isFalse);
    expect(await File(outcome.path!).exists(), isTrue);
    expect(p.basename(outcome.path!), endsWith('.apk'));

    final badUpdater = updaterWith((_) async => http.Response.bytes(bytes, 200));
    final badPackage = UpdatePackage(
      url: 'https://example.com/app.apk',
      size: bytes.length,
      sha1: 'a' * 40,
    );
    await expectLater(
      badUpdater.download(badPackage, isPaused: () => false),
      throwsA(isA<DownloadFailure>().having((e) => e.message, 'message', contains('校验失败'))),
    );
    final leftovers = Directory(p.join(tempDir.path, 'updates'))
        .listSync()
        .whereType<File>()
        .toList();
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

  group('后台下载（Android 前台服务）与应用内下载的分工', () {
    late DownloadCheckpointStore checkpoints;

    setUp(() {
      checkpoints = DownloadCheckpointStore(tempDir);
    });

    HttpAppUpdater withBackground(
      _FakeBackground background, {
      Future<http.Response> Function(http.Request request)? handler,
    }) {
      return HttpAppUpdater(
        settings: settings,
        clock: clock,
        clientFactory: () => MockClient(handler ?? (_) async => http.Response('', 500)),
        background: background,
        checkpoints: checkpoints,
        currentCode: 200,
      );
    }

    test('具备后台能力时交给原生下载，并把来源/路径/校验值传下去', () async {
      final bytes = utf8.encode('apk-bytes');
      final package = UpdatePackage(
        url: 'https://example.com/app.apk',
        size: bytes.length,
        sha1: sha1.convert(bytes).toString(),
      );
      late String target;
      final background = _FakeBackground(
        onDownload: (path) async {
          target = path;
          await File(path).writeAsBytes(bytes);
        },
        outcome: (path) => DownloadOutcome.completed(path),
      );

      final outcome = await withBackground(background).download(
        package,
        startSource: 1,
        isPaused: () => false,
      );

      expect(outcome.paused, isFalse);
      expect(background.calls, hasLength(1));
      expect(background.calls.single['sources'], ['https://example.com/app.apk']);
      expect(background.calls.single['sha1'], package.sha1);
      expect(background.calls.single['startSource'], 1);
      expect(background.calls.single['target'], target);
      expect(p.basename(target), endsWith('.apk'));
    });

    test('原生服务起不来：回退应用内下载，更新不被卡住', () async {
      final bytes = utf8.encode('fallback-bytes');
      final package = UpdatePackage(
        url: 'https://example.com/app.apk',
        size: bytes.length,
        sha1: sha1.convert(bytes).toString(),
      );
      final background = _FakeBackground(
        error: const BackgroundDownloadUnavailable(),
      );
      final outcome = await withBackground(
        background,
        handler: (_) async => http.Response.bytes(bytes, 200),
      ).download(package, isPaused: () => false);

      expect(outcome.paused, isFalse);
      expect(await File(outcome.path!).readAsBytes(), bytes);
    });

    test('暂停后断点落盘：重启（新实例）能恢复成「已暂停」并带字节数', () async {
      final package = UpdatePackage(
        url: 'https://example.com/app.apk',
        size: 4096,
        sha1: 'f' * 40,
      );
      final background = _FakeBackground(
        onDownload: (path) async {
          await File(path).writeAsBytes(List<int>.filled(1024, 7));
        },
        outcome: (_) => const DownloadOutcome.paused(),
      );

      final first = withBackground(background);
      final outcome = await first.download(package, isPaused: () => false);
      expect(outcome.paused, isTrue);

      final saved = await checkpoints.load();
      expect(saved, isNotNull);
      expect(saved!.status, UpdateDownloadStatus.paused);
      expect(saved.received, 1024);
      expect(saved.sha1, package.sha1);

      // 模拟进程被杀后重新进入：新实例 + 新后台对象（状态已丢）。
      final restarted = withBackground(_FakeBackground(supportedValue: false));
      final restored = await restarted.restoreSnapshot(package);
      expect(restored, isNotNull);
      expect(restored!.status, UpdateDownloadStatus.paused);
      expect(restored.received, 1024);
    });

    test('存档写着「下载中」但进程已重启：恢复成「已暂停」，可继续', () async {
      final package = UpdatePackage(
        url: 'https://example.com/app.apk',
        size: 4096,
        sha1: 'e' * 40,
      );
      final target = File(
        p.join(tempDir.path, 'updates', 'wordbook-eeeeeeee-universal.apk'),
      );
      await target.create(recursive: true);
      await target.writeAsBytes(List<int>.filled(2048, 1));
      await checkpoints.save(
        DownloadSnapshot(
          status: UpdateDownloadStatus.downloading,
          received: 2048,
          total: 4096,
          sha1: package.sha1,
          path: target.path,
          updatedAt: DateTime(2026, 12, 20),
        ),
      );

      final restored = await withBackground(
        _FakeBackground(supportedValue: false),
      ).restoreSnapshot(package);

      expect(restored!.status, UpdateDownloadStatus.paused);
      expect(restored.message, contains('中断'));
      expect(restored.received, 2048);
    });

    test('待安装状态：安装包还在且长度对得上才恢复，否则当没下过', () async {
      final package = UpdatePackage(
        url: 'https://example.com/app.apk',
        size: 16,
        sha1: 'd' * 40,
      );
      final target = File(
        p.join(tempDir.path, 'updates', 'wordbook-dddddddd-universal.apk'),
      );
      await target.create(recursive: true);
      await target.writeAsBytes(List<int>.filled(16, 3));
      await checkpoints.save(
        DownloadSnapshot(
          status: UpdateDownloadStatus.readyToInstall,
          received: 16,
          total: 16,
          sha1: package.sha1,
          path: target.path,
          updatedAt: DateTime(2026, 12, 20),
        ),
      );

      final updater = withBackground(_FakeBackground(supportedValue: false));
      final restored = await updater.restoreSnapshot(package);
      expect(restored!.status, UpdateDownloadStatus.readyToInstall);
      expect(restored.path, target.path);

      // 安装包被系统清掉：不能再提示「待安装」，否则点安装必然失败。
      await target.delete();
      expect(await updater.restoreSnapshot(package), isNull);
    });

    test('取消：删半成品与断点，恢复接口不再返回任务', () async {
      final package = UpdatePackage(
        url: 'https://example.com/app.apk',
        size: 4096,
        sha1: 'c' * 40,
      );
      final background = _FakeBackground(
        onDownload: (path) async {
          await File(path).writeAsBytes(List<int>.filled(512, 2));
        },
        outcome: (_) => const DownloadOutcome.cancelled(),
      );
      final updater = withBackground(background);
      final outcome = await updater.download(package, isPaused: () => false);
      expect(outcome.cancelled, isTrue);

      await updater.cancelBackgroundDownload();
      expect(background.cancelCalls, 1);
      expect(await checkpoints.load(), isNull);
      expect(await Directory(p.join(tempDir.path, 'updates')).exists(), isFalse);
      expect(await updater.restoreSnapshot(package), isNull);
    });

    test('旧路径兼容：没有后台能力时仍走应用内下载并落断点', () async {
      final bytes = utf8.encode('legacy-path');
      final package = UpdatePackage(
        url: 'https://example.com/app.apk',
        size: bytes.length,
        sha1: sha1.convert(bytes).toString(),
      );
      final updater = HttpAppUpdater(
        settings: settings,
        clock: clock,
        clientFactory: () => MockClient((_) async => http.Response.bytes(bytes, 200)),
        checkpoints: checkpoints,
        currentCode: 200,
      );

      expect(await updater.supported(), isFalse);
      final outcome = await updater.download(package, isPaused: () => false);
      expect(outcome.paused, isFalse);
      expect(await File(outcome.path!).length(), bytes.length);

      final saved = await checkpoints.load();
      expect(saved!.status, UpdateDownloadStatus.readyToInstall);
      expect(saved.received, bytes.length);
    });
  });
}

/// 假的后台下载端口：记录调用、按需造出半成品文件。
class _FakeBackground implements BackgroundUpdateDownloader {
  _FakeBackground({
    this.supportedValue = true,
    this.outcome,
    this.error,
    this.onDownload,
  });

  bool supportedValue;
  DownloadOutcome Function(String target)? outcome;
  Object? error;
  Future<void> Function(String target)? onDownload;

  final List<Map<String, Object?>> calls = [];
  final StreamController<DownloadSnapshot> controller =
      StreamController<DownloadSnapshot>.broadcast();
  int pauseCalls = 0;
  int cancelCalls = 0;

  @override
  Future<bool> supported() async => supportedValue;

  @override
  Stream<DownloadSnapshot> get snapshots => controller.stream;

  @override
  Future<DownloadSnapshot?> restoreSnapshot(UpdatePackage package) async => null;

  @override
  Future<DownloadOutcome> startBackgroundDownload(
    UpdatePackage package, {
    required String target,
    int startSource = 0,
    void Function(DownloadProgress progress)? onProgress,
    required bool Function() isPaused,
  }) async {
    calls.add({
      'target': target,
      'sources': package.sources,
      'sha1': package.sha1,
      'size': package.size,
      'startSource': startSource,
    });
    await onDownload?.call(target);
    onProgress?.call(
      DownloadProgress(
        received: 1,
        total: package.size,
        speed: 0,
        sourceIndex: startSource,
        sourceCount: package.sources.length,
      ),
    );
    if (error != null) throw error!;
    return outcome?.call(target) ?? const DownloadOutcome.paused();
  }

  @override
  Future<void> pauseBackgroundDownload() async => pauseCalls++;

  @override
  Future<void> cancelBackgroundDownload() async => cancelCalls++;
}
