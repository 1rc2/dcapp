import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/app_version.dart';
import '../../core/clock.dart';
import '../../core/settings_keys.dart';
import '../../domain/repositories/repositories.dart';
import '../../domain/update/update_manifest.dart';
import '../../domain/update/update_port.dart';
import '../../platform/update/device_abi.dart';
import '../../platform/update/package_installer.dart';
import 'download_checkpoint_store.dart';
import 'update_downloader.dart';

/// 版本检查与下载。
///
/// 边界（06 文档 B4）：
///   * 清单解析失败 / schema 不认识 → 当作「无更新」，不弹窗、不崩溃；
///   * 网络失败由调用方决定提示（手动检查提示，自动检查静默）；
///   * 下载必须校验 sha1，不匹配立即删文件；
///   * 安装器拉不起来时降级浏览器，绝不把用户卡住。
///
/// 0.15.1：Android 走原生前台服务（切后台/锁屏继续下载、通知栏进度），
/// 其它平台仍用应用内 [ResumableDownloader]；两条路径共用同一套状态口径
/// 与断点存档，旧调用方（只认 [AppUpdater.download]）行为不变。
class HttpAppUpdater implements AppUpdater, BackgroundUpdateDownloader {
  HttpAppUpdater({
    required SettingsRepository settings,
    Clock clock = const SystemClock(),
    http.Client Function()? clientFactory,
    PackageInstaller installer = const PackageInstaller(),
    ResumableDownloader? downloader,
    DeviceAbi deviceAbi = const DeviceAbi(),
    BackgroundUpdateDownloader? background,
    DownloadCheckpointStore? checkpoints,
    this.manifestUrl = updateManifestUrl,
    this.currentCode = appVersionCode,
    this.channel = appChannel,
  }) : _settings = settings,
       _clock = clock,
       _clientFactory = clientFactory ?? http.Client.new,
       _installer = installer,
       _downloader =
           downloader ?? ResumableDownloader(clientFactory: clientFactory),
       _deviceAbi = deviceAbi,
       _background = background,
       _checkpoints = checkpoints;

  final SettingsRepository _settings;
  final Clock _clock;
  final http.Client Function() _clientFactory;
  final PackageInstaller _installer;
  final ResumableDownloader _downloader;
  final DeviceAbi _deviceAbi;

  /// 原生后台下载（Android）；null 表示当前平台没有。
  final BackgroundUpdateDownloader? _background;

  /// 断点存档；null 表示不落盘（单元测试的纯函数场景）。
  final DownloadCheckpointStore? _checkpoints;

  final String manifestUrl;
  final int currentCode;
  final String channel;

  /// 进度存档节流：避免每 250ms 一次磁盘写。
  static const Duration _checkpointInterval = Duration(seconds: 1);

  static const Duration checkTimeout = Duration(seconds: 10);

  @override
  Future<UpdateCheck> check() async {
    final client = _clientFactory();
    try {
      final response = await client
          .get(
            Uri.parse(manifestUrl),
            headers: const {'Cache-Control': 'no-cache'},
          )
          .timeout(checkTimeout);
      if (response.statusCode != 200) {
        throw UpdateFailure('检查更新失败（HTTP ${response.statusCode}）。');
      }
      Object? json;
      try {
        json = jsonDecode(response.body);
      } on FormatException {
        // 清单坏了就是「没有更新」，不是用户能修的错误。
        return UpdateCheck.none(currentCode: currentCode);
      }
      final manifest = UpdateManifest.tryParse(json);
      final check = evaluateUpdate(
        manifest,
        currentCode: currentCode,
        currentChannel: channel,
      );
      await _settings.write(
        SettingKeys.updateLastCheckAt,
        _clock.now().toIso8601String(),
      );
      return check;
    } on TimeoutException {
      throw const UpdateFailure('检查更新失败，网络不可达。', isNetwork: true);
    } on UpdateFailure {
      rethrow;
    } on Object {
      throw const UpdateFailure('检查更新失败，网络不可达。', isNetwork: true);
    } finally {
      client.close();
    }
  }

  @override
  Future<List<String>> deviceAbis() => _deviceAbi.supportedAbis();

  @override
  Future<DownloadOutcome> download(
    UpdatePackage package, {
    int startSource = 0,
    void Function(DownloadProgress progress)? onProgress,
    required bool Function() isPaused,
  }) async {
    // 文件名带 sha1 前缀：换版本不会误续传旧文件，同一版本重试还能接着下。
    final temp = await getTemporaryDirectory();
    final directory = Directory(p.join(temp.path, 'updates'));
    await directory.create(recursive: true);
    final suffix = package.abi ?? 'universal';
    final target = File(
      p.join(
        directory.path,
        'wordbook-${package.sha1.substring(0, 8)}-$suffix.apk',
      ),
    );

    // 清理其它版本/ABI 的残留，避免缓存越堆越大；当前目标文件保留以便续传。
    await for (final entity in directory.list()) {
      if (entity is File && entity.path != target.path) {
        await entity.delete();
      }
    }

    final remember = _progressRecorder(package, target.path, onProgress);
    DownloadOutcome? outcome;
    if (await supported()) {
      try {
        outcome = await _background!.startBackgroundDownload(
          package,
          target: target.path,
          startSource: startSource,
          onProgress: remember,
          isPaused: isPaused,
        );
      } on BackgroundDownloadUnavailable {
        // 原生服务没起来（旧安装包/系统限制）：回退应用内下载，不打断用户。
        outcome = null;
      }
    }

    outcome ??= await _downloader.download(
      package: package,
      target: target,
      startSource: startSource,
      onProgress: remember,
      isPaused: isPaused,
    );

    await _recordOutcome(package, target, outcome);
    return outcome;
  }

  /// 把进度回调透传给 UI，同时节流落盘（进程被杀后能恢复「已下载到哪」）。
  void Function(DownloadProgress progress) _progressRecorder(
    UpdatePackage package,
    String path,
    void Function(DownloadProgress progress)? onProgress,
  ) {
    var lastWrite = DateTime.fromMillisecondsSinceEpoch(0);
    return (progress) {
      onProgress?.call(progress);
      final now = DateTime.now();
      final store = _checkpoints;
      if (store == null) return;
      if (now.difference(lastWrite) < _checkpointInterval) return;
      lastWrite = now;
      unawaited(
        store.save(
          DownloadSnapshot(
            status: UpdateDownloadStatus.downloading,
            received: progress.received,
            total: progress.total,
            speed: progress.speed,
            sourceIndex: progress.sourceIndex,
            sourceCount: progress.sourceCount,
            sha1: package.sha1,
            path: path,
            updatedAt: now,
          ),
        ),
      );
    };
  }

  /// 下载收尾：把最终状态写进断点存档，重启后页面能直接显示真实状态。
  Future<void> _recordOutcome(
    UpdatePackage package,
    File target,
    DownloadOutcome outcome,
  ) async {
    final store = _checkpoints;
    if (outcome.cancelled) {
      await store?.clear();
      return;
    }
    if (store == null) return;
    final now = DateTime.now();
    var received = 0;
    try {
      if (await target.exists()) received = await target.length();
    } on FileSystemException {
      received = 0;
    }
    if (outcome.paused) {
      await store.save(
        DownloadSnapshot(
          status: UpdateDownloadStatus.paused,
          received: received,
          total: package.size,
          sha1: package.sha1,
          path: target.path,
          updatedAt: now,
        ),
      );
      return;
    }
    await store.save(
      DownloadSnapshot(
        status: UpdateDownloadStatus.readyToInstall,
        received: received,
        total: package.size,
        sha1: package.sha1,
        path: outcome.path ?? target.path,
        updatedAt: now,
      ),
    );
  }

  @override
  Future<bool> supported() async {
    final background = _background;
    if (background == null) return false;
    try {
      return await background.supported();
    } on Object {
      return false;
    }
  }

  @override
  Stream<DownloadSnapshot> get snapshots =>
      _background?.snapshots ?? const Stream<DownloadSnapshot>.empty();

  @override
  Future<DownloadSnapshot?> restoreSnapshot(UpdatePackage package) async {
    if (await supported()) {
      final restored = await _background!.restoreSnapshot(package);
      if (restored != null) return restored;
    }
    final saved = await _checkpoints?.load();
    if (saved == null || saved.sha1 != package.sha1) return null;
    if (saved.status == UpdateDownloadStatus.idle ||
        saved.status == UpdateDownloadStatus.cancelled) {
      return null;
    }
    final path = saved.path;
    if (path == null) return null;
    final file = File(path);
    final exists = await file.exists();
    if (!exists) return null;
    final length = await file.length();
    if (saved.status == UpdateDownloadStatus.readyToInstall) {
      // 安装包被清理过就不该再提示「待安装」，否则点安装会失败。
      return length == package.size ? saved : null;
    }
    // 存档里写着「下载中」但进程已经重启：真实状态只能是「已暂停」。
    if (saved.status.isActive) {
      return saved.copyWith(
        status: UpdateDownloadStatus.paused,
        received: length,
        speed: 0,
        message: '下载被系统中断，进度已保留，可以继续。',
        updatedAt: DateTime.now(),
      );
    }
    return saved.copyWith(received: length);
  }

  @override
  Future<DownloadOutcome> startBackgroundDownload(
    UpdatePackage package, {
    required String target,
    int startSource = 0,
    void Function(DownloadProgress progress)? onProgress,
    required bool Function() isPaused,
  }) async {
    final background = _background;
    if (background == null || !await supported()) {
      throw const BackgroundDownloadUnavailable();
    }
    return background.startBackgroundDownload(
      package,
      target: target,
      startSource: startSource,
      onProgress: onProgress,
      isPaused: isPaused,
    );
  }

  @override
  Future<void> pauseBackgroundDownload() async {
    await _background?.pauseBackgroundDownload();
  }

  @override
  Future<void> cancelBackgroundDownload() async {
    await _background?.cancelBackgroundDownload();
    await _checkpoints?.clear();
    // 取消 = 不要这个包了：半成品一并删掉，避免下次误续传。
    try {
      final temp = await getTemporaryDirectory();
      final directory = Directory(p.join(temp.path, 'updates'));
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } on FileSystemException {
      // 删不掉就留着，下次下载会按 sha1 覆盖/续传。
    }
  }


  @override
  Future<InstallResult> install(String apkPath) async {
    if (!Platform.isAndroid) return InstallResult.unsupported;
    final code = await _installer.installApk(apkPath);
    return switch (code) {
      'ok' => InstallResult.launched,
      'permission' => InstallResult.permissionDenied,
      _ => InstallResult.installerUnavailable,
    };
  }

  @override
  Future<void> openDownloadPage() async {
    await _installer.openUrl(downloadPageUrl);
  }

  @override
  Future<bool> shouldPrompt(
    UpdateManifest manifest, {
    required bool forced,
  }) async {
    if (forced) return true;
    final code = await _settings.readInt(
      SettingKeys.updateLastPromptCode,
      fallback: -1,
    );
    final raw = await _settings.read(SettingKeys.updateLastPromptAt);
    return shouldPromptUpdate(
      check: UpdateCheck(
        manifest: manifest,
        urgency: forced ? UpdateUrgency.forced : UpdateUrgency.optional,
        currentCode: currentCode,
      ),
      lastPromptCode: code == -1 ? null : code,
      lastPromptAt: raw == null ? null : DateTime.tryParse(raw),
      now: _clock.now(),
    );
  }

  @override
  Future<void> rememberPrompt(UpdateManifest manifest) async {
    final now = _clock.now().toIso8601String();
    await _settings.write(
      SettingKeys.updateLastPromptCode,
      '${manifest.versionCode}',
    );
    await _settings.write(SettingKeys.updateLastPromptAt, now);
  }

  @override
  Future<DateTime?> lastCheckAt() async {
    final raw = await _settings.read(SettingKeys.updateLastCheckAt);
    return raw == null ? null : DateTime.tryParse(raw);
  }
}
