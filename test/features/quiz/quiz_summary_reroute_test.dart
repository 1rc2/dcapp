import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wordbook/features/quiz/quiz_models.dart';
import 'package:wordbook/features/quiz/quiz_summary_page.dart';

QuizResult _result({List<String> wrongBookIds = const []}) => QuizResult(
  bookId: 'book_a',
  bookName: 'A 书',
  answers: const [],
  wrongEntries: const [
    QuizWrongEntry(
      word: 'apple',
      correctText: '苹果',
      chosen: '香蕉',
      source: null,
    ),
  ],
  startedAt: DateTime(2026, 12, 19, 10),
  finishedAt: DateTime(2026, 12, 19, 10, 5),
  wrongBookIds: wrongBookIds,
);

Future<void> _pump(WidgetTester tester, QuizResult result) async {
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(
    initialLocation: '/quiz/book_a/summary',
    routes: [
      GoRoute(
        path: '/quiz/:bookId/summary',
        builder: (context, state) => QuizSummaryPage(result: result),
      ),
      GoRoute(
        path: '/quiz/wrong',
        builder: (context, state) =>
            Scaffold(body: Text('跨书错词 ${(state.extra as List).length}')),
      ),
      GoRoute(
        path: '/quiz/:bookId',
        builder: (context, state) => const Scaffold(body: Text('单本错词')),
      ),
      GoRoute(
        path: '/plan',
        builder: (context, state) => const Scaffold(body: Text('计划页')),
      ),
      GoRoute(
        path: '/books',
        builder: (context, state) => const Scaffold(body: Text('词书列表')),
      ),
    ],
  );
  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('跨书错词局：再练错词回到同一跨书局', (tester) async {
    await _pump(tester, _result(wrongBookIds: const ['book_a', 'book_b']));
    await tester.tap(find.text('再练错词'));
    await tester.pumpAndSettle();
    expect(find.text('跨书错词 2'), findsOneWidget);
  });

  testWidgets('单本错词局：再练错词仍走单本模式', (tester) async {
    await _pump(tester, _result());
    await tester.tap(find.text('再练错词'));
    await tester.pumpAndSettle();
    expect(find.text('单本错词'), findsOneWidget);
  });
}
