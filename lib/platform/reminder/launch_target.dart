import 'package:flutter/services.dart';

/// 通知点击的落地目标。
///
/// 原生在通知 Intent 里带 `open_plan`：冷启动时存进 pending，等 Dart 启动后
/// 主动 consume 一次；App 已在前台时通过 `openTarget` 回调直接通知 Dart。
/// 消费一次即清空，避免每次回到 App 都被拉去计划页。
class LaunchTarget {
  const LaunchTarget._();

  static const MethodChannel _channel = MethodChannel('wordbook/platform');

  /// 冷启动：取一次就清空；失败按「没有目标」处理，不影响启动。
  static Future<String?> consume() async {
    try {
      return await _channel.invokeMethod<String>('consumeOpenTarget');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// App 已在前台时，原生通过同一个 channel 推过来。
  static void listen(void Function(String target) onTarget) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openTarget' && call.arguments is String) {
        onTarget(call.arguments as String);
      }
      return null;
    });
  }

  static void stopListening() {
    _channel.setMethodCallHandler(null);
  }
}
