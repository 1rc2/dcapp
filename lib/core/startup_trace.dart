import 'package:flutter/foundation.dart';

/// 启动阶段轻量打点：只读一次 [Stopwatch]，不参与业务逻辑。
///
/// 默认只在 debug 构建输出。release 包需要看数据时用
/// `--dart-define=WB_STARTUP_TRACE=true` 构建，再用
/// `adb logcat -s flutter | grep '\[startup\]'` 过滤。
class StartupTrace {
  StartupTrace._();

  static const bool _forced = bool.fromEnvironment('WB_STARTUP_TRACE');
  static bool get _enabled => _forced || kDebugMode;

  static final Stopwatch _watch = Stopwatch();

  /// 在 `main()` 第一行调用，作为计时起点。
  static void begin() {
    _watch
      ..reset()
      ..start();
  }

  /// 记录一个阶段，输出自 [begin] 起的累计毫秒数。
  static void mark(String stage) {
    if (!_enabled) return;
    debugPrint('[startup] $stage +${_watch.elapsedMilliseconds}ms');
  }
}
