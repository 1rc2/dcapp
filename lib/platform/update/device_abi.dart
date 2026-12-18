import 'dart:io';

import 'package:flutter/services.dart';

/// 读取设备支持的 ABI。
///
/// Android 用 `Build.SUPPORTED_ABIS`（顺序即首选顺序）；原生通道不可用时
/// 退回 Dart VM 架构字符串，保证至少能选到一个大类，最后才退回通用包。
class DeviceAbi {
  const DeviceAbi();

  static const MethodChannel _channel = MethodChannel('wordbook/platform');

  Future<List<String>> supportedAbis() async {
    try {
      final list = await _channel.invokeListMethod<String>('supportedAbis');
      if (list != null && list.isNotEmpty) return list;
    } on MissingPluginException {
      // 原生实现缺失（例如测试环境）时继续用兜底推断。
    } on PlatformException {
      // 同上。
    }
    return _fromPlatformVersion();
  }

  static List<String> _fromPlatformVersion() {
    final version = Platform.version.toLowerCase();
    if (version.contains('arm64') || version.contains('aarch64')) {
      return const ['arm64-v8a'];
    }
    if (version.contains('arm')) return const ['armeabi-v7a'];
    if (version.contains('x64') || version.contains('x86_64')) {
      return const ['x86_64'];
    }
    return const [];
  }
}
