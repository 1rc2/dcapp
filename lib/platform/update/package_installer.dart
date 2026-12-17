import 'package:flutter/services.dart';

/// 原生能力桥：安装 APK 与打开浏览器。
///
/// 安装失败（未授权「安装未知应用」、厂商拦截、iOS 不支持）返回 false，
/// 由调用方降级到浏览器下载，不把用户卡死在「无法更新」。
class PackageInstaller {
  const PackageInstaller();

  static const MethodChannel _channel = MethodChannel('wordbook/platform');

  Future<bool> installApk(String path) async {
    try {
      final result = await _channel.invokeMethod<String>('installApk', {
        'path': path,
      });
      return result == 'ok';
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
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
