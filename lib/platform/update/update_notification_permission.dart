import 'package:flutter/services.dart';

/// 通知权限（Android 13+ 运行时权限）。
///
/// 前台服务的通知是「切后台继续下载」唯一的进度可见入口：
/// 没有通知权限时下载照样能跑，但通知栏看不到进度，
/// 所以更新页需要能查/申请这个权限。
abstract interface class UpdateNotificationPermission {
  /// 当前是否已授权；null 表示当前平台没有这个概念（iOS/桌面）或查询失败。
  Future<bool?> status();

  /// 弹系统授权框（Android 13+）；返回是否已授权。
  Future<bool> request();

  /// 打开系统通知设置（用户勾过「不再询问」时的唯一出路）。
  Future<void> openSettings();
}

class PlatformNotificationPermission implements UpdateNotificationPermission {
  const PlatformNotificationPermission();

  static const MethodChannel _channel = MethodChannel('wordbook/platform');

  @override
  Future<bool?> status() async {
    try {
      return await _channel.invokeMethod<bool>('notificationPermission');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<bool> request() async {
    try {
      return await _channel.invokeMethod<bool>('requestNotificationPermission') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> openSettings() async {
    try {
      await _channel.invokeMethod<void>('openNotificationSettings');
    } on MissingPluginException {
      // 没有原生实现时无能为力，静默即可。
    } on PlatformException {
      // 同上。
    }
  }
}
