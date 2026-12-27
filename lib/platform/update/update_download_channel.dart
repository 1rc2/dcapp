import 'dart:async';

import 'package:flutter/services.dart';

/// 原生后台下载的通道契约（便于单测替换成假实现）。
///
/// 原生侧（Android 前台服务）负责真正落盘、续传、sha1 校验与通知栏进度；
/// Dart 侧只发指令、收状态。
abstract interface class UpdateDownloadTransport {
  /// 原生实现是否可用（Android 且有服务实现）。
  Future<bool> available();

  /// 交给前台服务下载；返回 false 表示没起来（调用方回退应用内下载）。
  Future<bool> start({
    required String path,
    required List<String> sources,
    required String sha1,
    required int size,
    required int startSource,
    String? title,
  });

  Future<void> pause();

  Future<bool> resume();

  Future<void> cancel();

  /// 当前状态；原生进程刚重启（服务没在跑）时也返回上次落盘的状态。
  Future<Map<Object?, Object?>?> status();

  /// 状态事件流（含通知栏暂停/继续/取消引起的变化）。
  Stream<Map<Object?, Object?>> events();
}

/// 通过 MethodChannel + EventChannel 和原生前台服务通信。
class MethodChannelUpdateDownloadTransport implements UpdateDownloadTransport {
  const MethodChannelUpdateDownloadTransport();

  static const MethodChannel _methods = MethodChannel('wordbook/update_download');
  static const EventChannel _events = EventChannel(
    'wordbook/update_download/events',
  );

  @override
  Future<bool> available() async {
    try {
      return await _methods.invokeMethod<bool>('available') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> start({
    required String path,
    required List<String> sources,
    required String sha1,
    required int size,
    required int startSource,
    String? title,
  }) async {
    try {
      final ok = await _methods.invokeMethod<bool>('start', {
        'path': path,
        'sources': sources,
        'sha1': sha1,
        'size': size,
        'startSource': startSource,
        'title': title,
      });
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> pause() async {
    try {
      await _methods.invokeMethod<void>('pause');
    } on MissingPluginException {
      // 没有原生实现时无需报错：调用方会走应用内下载。
    } on PlatformException {
      // 同上，服务已退出时也是这个路径。
    }
  }

  @override
  Future<bool> resume() async {
    try {
      return await _methods.invokeMethod<bool>('resume') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> cancel() async {
    try {
      await _methods.invokeMethod<void>('cancel');
    } on MissingPluginException {
      // 忽略：本来就没有后台任务。
    } on PlatformException {
      // 同上。
    }
  }

  @override
  Future<Map<Object?, Object?>?> status() async {
    try {
      return await _methods.invokeMapMethod<Object?, Object?>('status');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Stream<Map<Object?, Object?>> events() {
    return _events.receiveBroadcastStream().where((event) {
      return event is Map;
    }).map((event) => event as Map<Object?, Object?>);
  }
}
