import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app/router.dart';
import 'core/startup_trace.dart';
import 'features/bootstrap/database_error_page.dart';

void main() {
  StartupTrace.begin();
  StartupTrace.mark('main');
  runApp(const ProviderScope(child: WordbookApp()));
  StartupTrace.mark('runApp');
}

class WordbookApp extends ConsumerWidget {
  const WordbookApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AppBootstrap(routerConfig: ref.watch(routerProvider));
  }
}
