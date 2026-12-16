import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/feature_providers.dart';
import '../../core/failure.dart';
import '../common/app_theme.dart';

/// 启动门：数据库不可用时展示阻断页，而不是白屏或崩溃。
class AppBootstrap extends ConsumerWidget {
  const AppBootstrap({super.key, required this.routerConfig});

  final RouterConfig<Object> routerConfig;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bootstrap = ref.watch(bootstrapProvider);
    return bootstrap.when(
      loading: () => MaterialApp(
        title: '自制背单词',
        theme: AppTheme.light(),
        home: const Scaffold(
          body: Center(child: CircularProgressIndicator()),
        ),
      ),
      error: (error, stack) => MaterialApp(
        title: '自制背单词',
        theme: AppTheme.light(),
        home: DatabaseErrorPage(error: error),
      ),
      data: (_) => MaterialApp.router(
        title: '自制背单词',
        theme: AppTheme.light(),
        routerConfig: routerConfig,
      ),
    );
  }
}

/// 数据库阻断页：旧开发库提示卸载重装；其他错误给重试与详情。
class DatabaseErrorPage extends ConsumerWidget {
  const DatabaseErrorPage({super.key, required this.error});

  final Object error;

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
                  style: TextStyle(fontSize: 14, height: 1.6, color: scheme.onSurfaceVariant),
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
                  onPressed: () => ref.invalidate(bootstrapProvider),
                  child: const Text('重试'),
                ),
                const SizedBox(height: 8),
                ExpansionTile(
                  title: const Text('查看详情', style: TextStyle(fontSize: 12)),
                  children: [
                    Text(
                      '$error',
                      style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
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
