import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/app_version.dart';
import '../../core/clock.dart';
import '../../core/settings_keys.dart';
import '../../domain/repositories/repositories.dart';
import '../../domain/update/update_manifest.dart';
import '../../domain/update/update_port.dart';
import '../../platform/update/package_installer.dart';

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
    this.manifestUrl = updateManifestUrl,
    this.currentCode = appVersionCode,
    this.channel = appChannel,
  }) : _settings = settings,
       _clock = clock,
       _clientFactory = clientFactory ?? http.Client.new,
       _installer = installer;

  final SettingsRepository _settings;
  final Clock _clock;
  final http.Client Function() _clientFactory;
  final PackageInstaller _installer;
  final String manifestUrl;
  final int currentCode;
  final String channel;

  static const Duration checkTimeout = Duration(seconds: 10);
  static const Duration idleTimeout = Duration(seconds: 30);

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
  Future<String> download(
    UpdateManifest manifest, {
    void Function(int received, int? total)? onProgress,
  }) async {
    final client = _clientFactory();
    File? target;
    try {
      final temp = await getTemporaryDirectory();
      final directory = Directory(p.join(temp.path, 'updates'));
      await directory.create(recursive: true);
      // 清掉上一次的半成品，避免多个 apk 占空间。
      await for (final entity in directory.list()) {
        if (entity is File) {
          await entity.delete();
        }
      }
      final safeVersion = manifest.versionName.replaceAll(
        RegExp(r'[^0-9A-Za-z._-]'),
        '_',
      );
      target = File(p.join(directory.path, 'wordbook-$safeVersion.apk'));

      final request = http.Request('GET', Uri.parse(manifest.url));
      final response = await client.send(request).timeout(checkTimeout);
      if (response.statusCode != 200) {
        throw const UpdateFailure('下载失败，检查存储空间后重试。');
      }

      final sink = target.openWrite();
      var received = 0;
      try {
        await for (final chunk in response.stream.timeout(idleTimeout)) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, response.contentLength);
        }
      } finally {
        await sink.flush();
        await sink.close();
      }

      final digest = await sha1.bind(target.openRead()).first;
      if (digest.toString().toLowerCase() != manifest.sha1.toLowerCase()) {
        await target.delete();
        throw const UpdateFailure('安装包校验失败，已删除，请重试。');
      }
      return target.path;
    } on TimeoutException {
      if (target != null && await target.exists()) await target.delete();
      throw const UpdateFailure('下载超时，检查网络后重试。', isNetwork: true);
    } on UpdateFailure {
      rethrow;
    } on Object {
      if (target != null && await target.exists()) await target.delete();
      throw const UpdateFailure('下载失败，检查存储空间后重试。');
    } finally {
      client.close();
    }
  }

  @override
  Future<bool> install(String apkPath) async {
    if (!Platform.isAndroid) return false;
    return _installer.installApk(apkPath);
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
