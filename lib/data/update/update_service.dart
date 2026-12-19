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
import 'update_downloader.dart';

/// 版本检查与下载。
///
/// 边界（06 文档 B4）：
///   * 清单解析失败 / schema 不认识 → 当作「无更新」，不弹窗、不崩溃；
///   * 网络失败由调用方决定提示（手动检查提示，自动检查静默）；
///   * 下载必须校验 sha1，不匹配立即删文件；
///   * 安装器拉不起来时降级浏览器，绝不把用户卡住。
class HttpAppUpdater implements AppUpdater {
  HttpAppUpdater({
    required SettingsRepository settings,
    Clock clock = const SystemClock(),
    http.Client Function()? clientFactory,
    PackageInstaller installer = const PackageInstaller(),
    ResumableDownloader? downloader,
    DeviceAbi deviceAbi = const DeviceAbi(),
    this.manifestUrl = updateManifestUrl,
    this.currentCode = appVersionCode,
    this.channel = appChannel,
  }) : _settings = settings,
       _clock = clock,
       _clientFactory = clientFactory ?? http.Client.new,
       _installer = installer,
       _downloader =
           downloader ?? ResumableDownloader(clientFactory: clientFactory),
       _deviceAbi = deviceAbi;

  final SettingsRepository _settings;
  final Clock _clock;
  final http.Client Function() _clientFactory;
  final PackageInstaller _installer;
  final ResumableDownloader _downloader;
  final DeviceAbi _deviceAbi;
  final String manifestUrl;
  final int currentCode;
  final String channel;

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

    return _downloader.download(
      package: package,
      target: target,
      startSource: startSource,
      onProgress: onProgress,
      isPaused: isPaused,
    );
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
