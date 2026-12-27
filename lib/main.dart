import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app/router.dart';
import 'core/startup_trace.dart';
import 'features/bootstrap/database_error_page.dart';
import 'platform/reminder/launch_target.dart';

void main() {
  StartupTrace.begin();
  StartupTrace.mark('main');
  runApp(const ProviderScope(child: WordbookApp()));
  StartupTrace.mark('runApp');
}

class WordbookApp extends ConsumerStatefulWidget {
  const WordbookApp({super.key});

  @override
  ConsumerState<WordbookApp> createState() => _WordbookAppState();
}

class _WordbookAppState extends ConsumerState<WordbookApp> {
  @override
  void initState() {
    super.initState();
    // 点通知进来：冷启动读一次，前台时由原生回调推过来。
    LaunchTarget.listen(_openTarget);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final target = await LaunchTarget.consume();
      if (target != null) _openTarget(target);
    });
  }

  @override
  void dispose() {
    LaunchTarget.stopListening();
    super.dispose();
  }

  void _openTarget(String target) {
    if (!mounted) return;
    if (target == 'plan') {
      ref.read(routerProvider).go('/plan');
      return;
    }
    // 更新包下载完成的通知：点进来直接落到更新页，由页面拉起安装器。
    if (target == 'update') {
      ref.read(routerProvider).go('/settings/update');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppBootstrap(routerConfig: ref.watch(routerProvider));
  }
}
