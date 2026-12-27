import 'dart:async';
import 'dart:io';

import '../../domain/update/update_manifest.dart';
import '../../domain/update/update_port.dart';
import '../../platform/update/update_download_channel.dart';

/// Android 前台服务版下载器。
///
/// 分工：真正的字节读写、换源、断点、sha1 都在原生服务里完成
/// （切后台/锁屏/息屏都不会被 Flutter 引擎暂停影响），
/// 这里只负责下指令、把状态流翻译成 [DownloadProgress]/[DownloadOutcome]，
/// 并在服务没响应时给出可读的失败原因。
class AndroidBackgroundDownloader implements BackgroundUpdateDownloader {
  AndroidBackgroundDownloader({
    UpdateDownloadTransport? transport,
    this.stallTimeout = const Duration(seconds: 120),
    this.pauseTimeout = const Duration(seconds: 5),
    this.pollInterval = const Duration(milliseconds: 400),
    bool Function()? isAndroid,
  }) : _transport = transport ?? const MethodChannelUpdateDownloadTransport(),
       _isAndroid = isAndroid ?? (() => Platform.isAndroid);

  final UpdateDownloadTransport _transport;
  final bool Function() _isAndroid;

  /// 多久没有状态更新就判定「服务失联」。
  final Duration stallTimeout;

  /// 点暂停后等原生落盘的最长时间。
  final Duration pauseTimeout;

  /// 轮询 isPaused 的间隔（端口只有轮询接口）。
  final Duration pollInterval;

  @override
  Future<bool> supported() async {
    if (!_isAndroid()) return false;
    return _transport.available();
  }

  @override
  Stream<DownloadSnapshot> get snapshots => _transport
      .events()
      .map(DownloadSnapshot.tryParse)
      .where((snapshot) => snapshot != null)
      .cast<DownloadSnapshot>();

  @override
  Future<DownloadSnapshot?> restoreSnapshot(UpdatePackage package) async {
    DownloadSnapshot? snapshot;
    try {
      snapshot = DownloadSnapshot.tryParse(await _transport.status());
    } on Object {
      snapshot = null;
    }
    if (snapshot == null || snapshot.sha1 != package.sha1) return null;
    if (snapshot.status == UpdateDownloadStatus.idle) return null;
    return _align(snapshot);
  }

  /// 快照里的 received 必须和磁盘上的半成品一致：缓存被清过就从 0 算起；
  /// 「待安装」的包没了就直接判为没有任务（否则点安装必然失败）。
  Future<DownloadSnapshot> _align(DownloadSnapshot snapshot) async {
    final path = snapshot.path;
    if (path == null) return snapshot;
    try {
      final file = File(path);
      if (!await file.exists()) {
        if (snapshot.status == UpdateDownloadStatus.readyToInstall) {
          return snapshot.copyWith(
            status: UpdateDownloadStatus.cancelled,
            received: 0,
            message: '安装包已被清理，需要重新下载。',
          );
        }
        return snapshot.copyWith(received: 0);
      }
      final length = await file.length();
      if (length != snapshot.received) {
        return snapshot.copyWith(received: length);
      }
      return snapshot;
    } on FileSystemException {
      return snapshot;
    }
  }

  @override
  Future<DownloadOutcome> startBackgroundDownload(
    UpdatePackage package, {
    required String target,
    int startSource = 0,
    void Function(DownloadProgress progress)? onProgress,
    required bool Function() isPaused,
  }) async {
    final completer = Completer<DownloadOutcome>();
    StreamSubscription<Map<Object?, Object?>>? subscription;
    Timer? watchdog;
    Timer? pausePoll;

    void complete(DownloadOutcome outcome) {
      if (completer.isCompleted) return;
      completer.complete(outcome);
    }

    void fail(DownloadFailure failure) {
      if (completer.isCompleted) return;
      completer.completeError(failure);
    }

    void armWatchdog() {
      watchdog?.cancel();
      watchdog = Timer(stallTimeout, () {
        fail(
          const DownloadFailure('后台下载没有响应（已保留进度），可以点继续下载重试。'),
        );
      });
    }

    void onSnapshot(DownloadSnapshot snapshot) {
      if (snapshot.sha1.isNotEmpty && snapshot.sha1 != package.sha1) return;
      armWatchdog();
      onProgress?.call(
        DownloadProgress(
          received: snapshot.received,
          total: snapshot.total,
          speed: snapshot.speed,
          sourceIndex: snapshot.sourceIndex,
          sourceCount: snapshot.sourceCount,
        ),
      );
      switch (snapshot.status) {
        case UpdateDownloadStatus.readyToInstall:
          final path = snapshot.path;
          if (path == null) {
            fail(const DownloadFailure('下载完成但安装包不见了，请重试。'));
          } else {
            complete(DownloadOutcome.completed(path));
          }
        case UpdateDownloadStatus.failed:
          fail(
            DownloadFailure(
              snapshot.message ?? '下载失败，进度已保留，可以重试。',
              kind: switch (snapshot.kind) {
                'checksum' => DownloadFailureKind.checksum,
                'storage' => DownloadFailureKind.storage,
                _ => DownloadFailureKind.network,
              },
            ),
          );
        case UpdateDownloadStatus.cancelled:
          complete(const DownloadOutcome.cancelled());
        case UpdateDownloadStatus.paused:
          complete(const DownloadOutcome.paused());
        case UpdateDownloadStatus.idle:
          break;
        case UpdateDownloadStatus.downloading:
        case UpdateDownloadStatus.verifying:
          break;
      }
    }

    try {
      subscription = _transport.events().listen((raw) {
        final snapshot = DownloadSnapshot.tryParse(raw);
        if (snapshot != null) onSnapshot(snapshot);
      });

      final started = await _transport.start(
        path: target,
        sources: package.sources,
        sha1: package.sha1,
        size: package.size,
        startSource: startSource,
      );
      if (!started) throw const BackgroundDownloadUnavailable();

      // 服务可能已经推进到别的状态（例如文件早就下完了），先对齐一次。
      final seeded = DownloadSnapshot.tryParse(await _transport.status());
      if (seeded != null) onSnapshot(seeded);
      armWatchdog();

      var pauseSent = false;
      pausePoll = Timer.periodic(pollInterval, (_) {
        if (pauseSent || !isPaused()) return;
        pauseSent = true;
        unawaited(_transport.pause());
        // 原生如果没能及时回写状态，也别把用户卡在「正在暂停」。
        Timer(pauseTimeout, () => complete(const DownloadOutcome.paused()));
      });

      return await completer.future;
    } finally {
      pausePoll?.cancel();
      watchdog?.cancel();
      await subscription?.cancel();
    }
  }

  @override
  Future<void> pauseBackgroundDownload() => _transport.pause();

  @override
  Future<void> cancelBackgroundDownload() => _transport.cancel();
}
