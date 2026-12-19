import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/ai_providers.dart';
import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/study_day.dart';
import '../settings/update_page.dart';
import '../../core/failure.dart';
import '../../core/startup_trace.dart';
import '../common/app_theme.dart';

/// 启动门：数据库打不开时展示阻断页，而不是白屏或崩溃。
///
/// 首帧只等「打开 + 版本校验」；全库完整性扫描不属于首屏必需工作，
/// 放在首屏渲染完成后再跑，失败时切换到阻断页。
class AppBootstrap extends ConsumerStatefulWidget {
  const AppBootstrap({super.key, required this.routerConfig});

  final RouterConfig<Object> routerConfig;

  @override
  ConsumerState<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends ConsumerState<AppBootstrap>
    with WidgetsBindingObserver {
  Object? _integrityError;
  bool _scheduled = false;
  String? _lastDayKey;
  DateTime? _pausedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lastDayKey = studyDayKey(ref.read(clockProvider).now());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 回到前台时校正「学习日」：跨过 04:00、改了系统时间或换了时区，
  /// 计划与统计必须重算，否则页面上还是昨天的数字。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _pausedAt = ref.read(clockProvider).now();
      return;
    }
    if (state != AppLifecycleState.resumed) return;
    final now = ref.read(clockProvider).now();
    final dayKey = studyDayKey(now);
    final pausedLong =
        _pausedAt != null && now.difference(_pausedAt!).inMinutes >= 5;
    if (dayKey == _lastDayKey && !pausedLong) return;
    _lastDayKey = dayKey;
    _pausedAt = null;
    ref.invalidate(studySummaryProvider);
    ref.invalidate(booksOverviewProvider);
    ref.invalidate(bookOverviewProvider);
    ref.invalidate(officialBookCardsProvider);
    ref.invalidate(aiAvailabilityProvider);
  }

  void _scheduleIntegrityCheck() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      StartupTrace.mark('firstContentFrame');
      // 给首屏让出主线程与 SQLite 连接，避免自检和首屏聚合查询抢锁。
      Future<void>.delayed(const Duration(milliseconds: 800), () async {
        try {
          await ref.read(integrityCheckProvider.future);
        } on Object catch (error) {
          if (!mounted) return;
          setState(() => _integrityError = error);
        }
        // 0.13：首屏稳定后把例句/词组/词根幂等铺进主库，
        // 避免用户第一次展开词条时卡在几万条插入上；失败不影响主功能。
        try {
          await ref.read(wordContentRepositoryProvider).ensureSeeded();
        } on Object {
          // 内容铺库失败只影响展示，下次展开词条会再试。
        }
        // 首屏稳定后再静默检查更新：失败不打扰，有更新才按频率弹窗。
        if (!mounted || !_shouldAutoCheckUpdates()) return;
        await runStartupUpdateCheck(context, ref);
      });
    });
  }

  /// 自动化测试里不联网，避免挂起的 HTTP 请求拖住 widget 测试。
  bool _shouldAutoCheckUpdates() {
    if (!Platform.isAndroid) return false;
    return !Platform.environment.containsKey('FLUTTER_TEST');
  }

  void _retryIntegrity() {
    setState(() {
      _integrityError = null;
      _scheduled = false;
    });
    ref.invalidate(integrityCheckProvider);
    _scheduleIntegrityCheck();
  }

  @override
  Widget build(BuildContext context) {
    final integrityError = _integrityError;
    if (integrityError != null) {
      return MaterialApp(
        title: '自制背单词',
        theme: AppTheme.light(),
        home: DatabaseErrorPage(
          error: integrityError,
          onRetry: _retryIntegrity,
        ),
      );
    }
    final bootstrap = ref.watch(bootstrapProvider);
    return bootstrap.when(
      loading: () => MaterialApp(
        title: '自制背单词',
        theme: AppTheme.light(),
        home: const Scaffold(body: Center(child: CircularProgressIndicator())),
      ),
      error: (error, stack) => MaterialApp(
        title: '自制背单词',
        theme: AppTheme.light(),
        home: DatabaseErrorPage(error: error),
      ),
      data: (_) {
        _scheduleIntegrityCheck();
        return MaterialApp.router(
          title: '自制背单词',
          theme: AppTheme.light(),
          routerConfig: widget.routerConfig,
        );
      },
    );
  }
}

/// 数据库阻断页：旧开发库提示卸载重装；其他错误给重试与详情。
class DatabaseErrorPage extends ConsumerWidget {
  const DatabaseErrorPage({super.key, required this.error, this.onRetry});

  final Object error;

  /// 自定义重试动作；为空时重新执行启动自检。
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final failure = error is AppFailure ? error as AppFailure : null;
    final message = failure?.message ?? '数据库暂时无法使用，操作没有完成。';
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.storage_outlined, size: 64, color: scheme.error),
                const SizedBox(height: 16),
                const Text(
                  '数据库无法使用',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.6,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (failure is DatabaseFailure) ...[
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.errorContainer.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text(
                      '卸载重装会清除本机词书与学习记录。若还能进入 App，请先在设置里导出备份。',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, height: 1.5),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: onRetry ?? () => ref.invalidate(bootstrapProvider),
                  child: const Text('重试'),
                ),
                const SizedBox(height: 8),
                ExpansionTile(
                  title: const Text('查看详情', style: TextStyle(fontSize: 12)),
                  children: [
                    Text(
                      '$error',
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
