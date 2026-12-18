import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/ai/ai_config_page.dart';
import '../features/ai/ai_home_page.dart';
import '../features/ai/chat_page.dart';
import '../features/ai/reading_test_page.dart';
import '../features/books/book_detail_page.dart';
import '../features/books/books_page.dart';
import '../features/import/file_import_page.dart';
import '../features/import/import_flow_args.dart';
import '../features/import/import_entry_page.dart';
import '../features/import/import_preview_page.dart';
import '../features/import/import_result_page.dart';
import '../features/import/paste_import_page.dart';
import '../features/library/book_library_page.dart';
import '../features/plan/plan_page.dart';
import '../features/quiz/quiz_models.dart';
import '../features/quiz/quiz_page.dart';
import '../features/quiz/quiz_summary_page.dart';
import '../features/search/search_page.dart';
import '../features/settings/learning_preferences_page.dart';
import '../features/settings/reminder_settings_page.dart';
import '../features/settings/settings_page.dart';
import '../features/settings/update_page.dart';
import '../features/stats/stats_page.dart';
import '../domain/repositories/repositories.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    initialLocation: '/books',
    routes: [
      ShellRoute(
        builder: (context, state, child) => _TabShell(location: state.uri.path, child: child),
        routes: [
          GoRoute(path: '/books', builder: (context, state) => const BooksPage()),
          GoRoute(path: '/plan', builder: (context, state) => const PlanPage()),
          GoRoute(path: '/stats', builder: (context, state) => const StatsPage()),
          GoRoute(path: '/ai', builder: (context, state) => const AiHomePage()),
        ],
      ),
      GoRoute(
        path: '/books/:bookId',
        builder: (context, state) {
          final filter = switch (state.uri.queryParameters['filter']) {
            'missing' => DefinitionFilter.missing,
            'user' => DefinitionFilter.userImport,
            'dict' => DefinitionFilter.localDict,
            _ => DefinitionFilter.all,
          };
          return BookDetailPage(bookId: state.pathParameters['bookId']!, initialFilter: filter);
        },
      ),
      GoRoute(path: '/settings', builder: (context, state) => const SettingsPage()),
      GoRoute(path: '/settings/ai', builder: (context, state) => const AiConfigPage()),
      GoRoute(
        path: '/ai/chat',
        builder: (context, state) => ChatPage(
          wordId: state.uri.queryParameters['wordId'],
          bookId: state.uri.queryParameters['bookId'],
        ),
      ),
      GoRoute(
        path: '/ai/reading',
        builder: (context, state) => ReadingTestPage(
          bookId: state.uri.queryParameters['bookId'],
        ),
      ),
      GoRoute(
        path: '/settings/learning',
        builder: (context, state) => const LearningPreferencesPage(),
      ),
      GoRoute(
        path: '/settings/reminder',
        builder: (context, state) => const ReminderSettingsPage(),
      ),
      GoRoute(path: '/settings/update', builder: (context, state) => const UpdatePage()),
      GoRoute(path: '/library', builder: (context, state) => const BookLibraryPage()),
      GoRoute(
        path: '/search',
        builder: (context, state) => SearchPage(
          bookId: state.uri.queryParameters['bookId'],
          bookTitle: state.uri.queryParameters['title'],
        ),
      ),
      GoRoute(
        path: '/import/:bookId',
        builder: (context, state) => ImportEntryPage(bookId: state.pathParameters['bookId']!),
      ),
      GoRoute(
        path: '/import/:bookId/paste',
        builder: (context, state) => PasteImportPage(bookId: state.pathParameters['bookId']!),
      ),
      GoRoute(
        path: '/import/:bookId/file',
        builder: (context, state) => FileImportPage(bookId: state.pathParameters['bookId']!),
      ),
      GoRoute(
        path: '/import/:bookId/pdf',
        builder: (context, state) => FileImportPage(
          bookId: state.pathParameters['bookId']!,
          pdfOnly: true,
        ),
      ),
      GoRoute(
        path: '/import/:bookId/preview',
        builder: (context, state) {
          final extra = state.extra;
          if (extra is! ImportPreviewArgs) return const _InvalidFlowPage();
          return ImportPreviewPage(args: extra);
        },
      ),
      GoRoute(
        path: '/import/:bookId/result',
        builder: (context, state) {
          final extra = state.extra;
          if (extra is! ImportResultArgs) return const _InvalidFlowPage();
          return ImportResultPage(args: extra);
        },
      ),
      GoRoute(
        path: '/quiz/:bookId',
        builder: (context, state) => QuizPage(
          bookId: state.pathParameters['bookId']!,
          mode: state.uri.queryParameters['mode'] == 'wrong' ? QuizMode.wrong : QuizMode.today,
        ),
      ),
      GoRoute(
        path: '/quiz/:bookId/summary',
        builder: (context, state) {
          final extra = state.extra;
          if (extra is! QuizResult) return const _InvalidFlowPage();
          return QuizSummaryPage(result: extra);
        },
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

class _TabShell extends StatelessWidget {
  const _TabShell({required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final index = tabIndexFor(location);
    return Scaffold(
      body: child,
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: (value) {
          switch (value) {
            case 0:
              context.go('/books');
            case 1:
              context.go('/plan');
            case 2:
              context.go('/stats');
            case 3:
              context.go('/ai');
          }
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.menu_book_outlined), label: '词书'),
          NavigationDestination(icon: Icon(Icons.event_note_outlined), label: '计划'),
          NavigationDestination(icon: Icon(Icons.bar_chart_outlined), label: '统计'),
          NavigationDestination(icon: Icon(Icons.auto_awesome_outlined), label: 'AI'),
        ],
      ),
    );
  }
}

class _InvalidFlowPage extends StatelessWidget {
  const _InvalidFlowPage();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('页面已失效')),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('这次导入的预览已失效，请重新选择内容。'),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => context.go('/books'),
              child: const Text('返回词书列表'),
            ),
          ],
        ),
      ),
    );
  }
}
