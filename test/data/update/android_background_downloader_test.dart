import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wordbook/data/update/android_background_downloader.dart';
import 'package:wordbook/domain/update/update_manifest.dart';
import 'package:wordbook/domain/update/update_port.dart';
import 'package:wordbook/platform/update/update_download_channel.dart';

/// 假的原生通道：只验证 Dart 侧的翻译与兜底，不碰真实网络/服务。
class _FakeTransport implements UpdateDownloadTransport {
  final StreamController<Map<Object?, Object?>> controller =
      StreamController<Map<Object?, Object?>>.broadcast();

  bool availableValue = true;
  bool startResult = true;
  Map<Object?, Object?>? statusValue;

  final List<Map<String, Object?>> starts = [];
  int pauseCalls = 0;
  int cancelCalls = 0;

  @override
  Future<bool> available() async => availableValue;

  @override
  Future<bool> start({
    required String path,
    required List<String> sources,
    required String sha1,
    required int size,
    required int startSource,
    String? title,
  }) async {
    starts.add({
      'path': path,
      'sources': sources,
      'sha1': sha1,
      'size': size,
      'startSource': startSource,
    });
    return startResult;
  }

  @override
  Future<void> pause() async => pauseCalls++;

  @override
  Future<bool> resume() async => true;

  @override
  Future<void> cancel() async => cancelCalls++;

  @override
  Future<Map<Object?, Object?>?> status() async => statusValue;

  @override
  Stream<Map<Object?, Object?>> events() => controller.stream;

  void emit(Map<String, Object?> snapshot) => controller.add(snapshot);

  Future<void> close() => controller.close();
}

const _sha = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

UpdatePackage _package({List<String> mirrors = const ['https://ghproxy.net/app.apk']}) {
  return UpdatePackage(
    url: 'https://example.com/app.apk',
    size: 1000,
    sha1: _sha,
    mirrors: mirrors,
  );
}

Map<String, Object?> _native({
  required String status,
  int received = 0,
  int total = 1000,
  double speed = 0,
  String sha1 = _sha,
  String? path,
  String? message,
  String? kind,
  int? updatedAt,
}) {
  return {
    'status': status,
    'received': received,
    'total': total,
    'speed': speed,
    'sourceIndex': 0,
    'sourceCount': 2,
    'sha1': sha1,
    'path': path,
    'message': message,
    'kind': kind,
    'updatedAt': updatedAt ?? DateTime.now().millisecondsSinceEpoch,
  };
}

void main() {
  late _FakeTransport transport;
  late Directory root;

  setUp(() async {
    transport = _FakeTransport();
    root = await Directory.systemTemp.createTemp('wordbook_bg_');
  });

  tearDown(() async {
    await transport.close();
    if (await root.exists()) await root.delete(recursive: true);
  });

  AndroidBackgroundDownloader downloader({bool android = true}) {
    return AndroidBackgroundDownloader(
      transport: transport,
      isAndroid: () => android,
      pollInterval: const Duration(milliseconds: 5),
      stallTimeout: const Duration(seconds: 5),
      pauseTimeout: const Duration(milliseconds: 200),
    );
  }

  test('非 Android 或原生不可用时 supported 为 false（页面据此走应用内下载）', () async {
    expect(await downloader(android: false).supported(), isFalse);
    transport.availableValue = false;
    expect(await downloader().supported(), isFalse);
    transport.availableValue = true;
    expect(await downloader().supported(), isTrue);
  });

  test('冷启动恢复：同一 sha1 且状态有效才认', () async {
    transport.statusValue = _native(status: 'paused', received: 400, total: 1000);
    final restored = await downloader().restoreSnapshot(_package());
    expect(restored, isNotNull);
    expect(restored!.status, UpdateDownloadStatus.paused);
    expect(restored.received, 400);

    // 换了版本（sha1 不同）：旧断点不能套到新包上。
    transport.statusValue = _native(status: 'paused', sha1: 'c' * 40);
    expect(await downloader().restoreSnapshot(_package()), isNull);

    // 没有任务。
    transport.statusValue = _native(status: 'idle');
    expect(await downloader().restoreSnapshot(_package()), isNull);

    transport.statusValue = null;
    expect(await downloader().restoreSnapshot(_package()), isNull);
  });

  test('恢复时按磁盘实际长度校正：缓存被清过就从 0 算', () async {
    final target = File(p.join(root.path, 'app.apk'));
    await target.writeAsBytes(List<int>.filled(320, 0));
    transport.statusValue = _native(
      status: 'paused',
      received: 640,
      path: target.path,
    );
    final restored = await downloader().restoreSnapshot(_package());
    expect(restored!.received, 320);

    await target.delete();
    final gone = await downloader().restoreSnapshot(_package());
    expect(gone!.received, 0);
  });

  test('「待安装」但安装包被清理：不再装作可以安装', () async {
    final target = File(p.join(root.path, 'gone.apk'));
    transport.statusValue = _native(
      status: 'readyToInstall',
      received: 1000,
      path: target.path,
    );
    final restored = await downloader().restoreSnapshot(_package());
    expect(restored!.status, UpdateDownloadStatus.cancelled);
    expect(restored.message, contains('重新下载'));
  });

  test('开始下载：把来源顺序/目标路径/sha1 交给原生，进度透传后完成', () async {
    final target = File(p.join(root.path, 'wordbook-bbbbbbbb-universal.apk'));
    final progress = <DownloadProgress>[];
    final future = downloader().startBackgroundDownload(
      _package(),
      target: target.path,
      startSource: 1,
      onProgress: progress.add,
      isPaused: () => false,
    );
    await pumpEventQueue();

    expect(transport.starts, hasLength(1));
    expect(transport.starts.single['sources'], [
      'https://example.com/app.apk',
      'https://ghproxy.net/app.apk',
    ]);
    expect(transport.starts.single['path'], target.path);
    expect(transport.starts.single['sha1'], _sha);
    expect(transport.starts.single['size'], 1000);
    expect(transport.starts.single['startSource'], 1);

    transport.emit(_native(status: 'downloading', received: 400, speed: 2000));
    await pumpEventQueue();
    transport.emit(_native(status: 'verifying', received: 1000));
    await pumpEventQueue();
    transport.emit(_native(status: 'readyToInstall', received: 1000, path: target.path));

    final outcome = await future;
    expect(outcome.paused, isFalse);
    expect(outcome.cancelled, isFalse);
    expect(outcome.path, target.path);
    expect(progress.map((item) => item.received), containsAllInOrder([400, 1000]));
    expect(progress.last.speed, isNotNull);
  });

  test('用户点暂停：通知原生落盘，返回「已暂停」而不是失败', () async {
    var paused = false;
    final future = downloader().startBackgroundDownload(
      _package(),
      target: p.join(root.path, 'app.apk'),
      onProgress: (_) => paused = true,
      isPaused: () => paused,
    );
    await pumpEventQueue();
    transport.emit(_native(status: 'downloading', received: 300));
    await pumpEventQueue();
    // 端口只有 isPaused() 轮询接口，等一轮轮询（5ms）再断言。
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(transport.pauseCalls, 1);
    transport.emit(_native(status: 'paused', received: 300));
    final outcome = await future;
    expect(outcome.paused, isTrue);
    expect(outcome.cancelled, isFalse);
  });

  test('原生报「校验失败」：抛 checksum 失败（页面提示重下）', () async {
    final future = downloader().startBackgroundDownload(
      _package(),
      target: p.join(root.path, 'app.apk'),
      isPaused: () => false,
    );
    await pumpEventQueue();
    transport.emit(
      _native(
        status: 'failed',
        received: 0,
        message: '安装包校验失败（sha1 不匹配），已删除，请稍后重试。',
        kind: 'checksum',
      ),
    );
    await expectLater(
      future,
      throwsA(
        isA<DownloadFailure>()
            .having((error) => error.isChecksum, 'isChecksum', isTrue)
            .having((error) => error.message, 'message', contains('sha1')),
      ),
    );
  });

  test('取消：返回取消结果，页面据此清空状态', () async {
    final future = downloader().startBackgroundDownload(
      _package(),
      target: p.join(root.path, 'app.apk'),
      isPaused: () => false,
    );
    await pumpEventQueue();
    transport.emit(_native(status: 'downloading', received: 100));
    await pumpEventQueue();
    transport.emit(_native(status: 'cancelled'));
    final outcome = await future;
    expect(outcome.cancelled, isTrue);
    expect(outcome.paused, isFalse);
  });

  test('原生没起来：抛 BackgroundDownloadUnavailable，调用方回退应用内下载', () async {
    transport.startResult = false;
    await expectLater(
      downloader().startBackgroundDownload(
        _package(),
        target: p.join(root.path, 'app.apk'),
        isPaused: () => false,
      ),
      throwsA(isA<BackgroundDownloadUnavailable>()),
    );
  });

  test('别的安装包的状态事件被忽略，不会污染当前任务', () async {
    final target = p.join(root.path, 'app.apk');
    final future = downloader().startBackgroundDownload(
      _package(),
      target: target,
      isPaused: () => false,
    );
    await pumpEventQueue();
    transport.emit(_native(status: 'readyToInstall', sha1: 'd' * 40, path: '/tmp/other.apk'));
    await pumpEventQueue();
    transport.emit(_native(status: 'readyToInstall', received: 1000, path: target));
    final outcome = await future;
    expect(outcome.path, target);
  });
}
