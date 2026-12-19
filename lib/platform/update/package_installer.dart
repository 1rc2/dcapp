import 'package:flutter/services.dart';

/// 原生能力桥：安装 APK 与打开浏览器。
///
/// 安装结果原样带回原生侧的原因码：`ok` / `permission` / `error`，
/// 由更新服务映射成 [InstallResult]，再由调用方降级到浏览器下载。
class PackageInstaller {
  const PackageInstaller();

  static const MethodChannel _channel = MethodChannel('wordbook/platform');

  /// 返回原生结果码；异常统一按 `error`（安装器拉不起来）处理。
  Future<String> installApk(String path) async {
    try {
      final result = await _channel.invokeMethod<String>('installApk', {
        'path': path,
      });
      return result ?? 'error';
    } on MissingPluginException {
      return 'error';
    } on PlatformException {
      return 'error';
    }
  }

  Future<bool> openUrl(String url) async {
    try {
      final result = await _channel.invokeMethod<String>('openUrl', {
        'url': url,
      });
      return result == 'ok';
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
