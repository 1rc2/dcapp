import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/app/di/providers.dart';
import 'package:wordbook/domain/repositories/repositories.dart';
import 'package:wordbook/features/common/app_theme.dart';
import 'package:wordbook/features/test/test_models.dart';
import 'package:wordbook/features/test/test_result_page.dart';
import 'package:wordbook/domain/study/test_quiz.dart';

class _RecordingItems implements WordItemRepository {
  final List<String> marked = [];

  @override
  Future<void> markWrongForRetry(String wordItemId) async {
    marked.add(wordItemId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

TestResult _result() {
  final now = DateTime(2026, 12, 19, 9);
  return TestResult(
    bookId: 'b1',
    bookName: '四级核心',
    entries: const [
      TestResultEntry(
        wordItemId: 'w1',
        word: 'alpha',
        correctText: 'n. 阿尔法',
        chosen: 'n. 贝塔',
        correct: false,
        kind: TestQuestionKind.wordToDefinition,
      ),
      TestResultEntry(
        wordItemId: 'w2',
        word: 'beta',
        correctText: 'beta',
        chosen: 'beta',
        correct: true,
        kind: TestQuestionKind.spelling,
      ),
    ],
    requestedQuestions: 10,
    startedAt: now,
    finishedAt: now.add(const Duration(minutes: 2)),
    saved: true,
  );
}

void main() {
  testWidgets('测试结果：不点按钮不写错词，点了才写并只写错词', (tester) async {
    final items = _RecordingItems();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [wordItemRepositoryProvider.overrideWithValue(items)],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: TestResultPage(result: _result()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('50%'), findsOneWidget);
    expect(find.textContaining('答对 1'), findsOneWidget);
    expect(find.text('alpha'), findsOneWidget);
    expect(items.marked, isEmpty, reason: '默认不进错词本');

    final button = find.byKey(const ValueKey('add-wrong-to-book'));
    expect(button, findsOneWidget);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(items.marked, ['w1']);
    expect(find.text('已加入错词本'), findsOneWidget);
  });

  testWidgets('全对：不显示加入错词按钮', (tester) async {
    final now = DateTime(2026, 12, 19, 9);
    final result = TestResult(
      bookId: 'b1',
      bookName: '四级核心',
      entries: const [
        TestResultEntry(
          wordItemId: 'w1',
          word: 'alpha',
          correctText: 'n. 阿尔法',
          chosen: 'n. 阿尔法',
          correct: true,
          kind: TestQuestionKind.wordToDefinition,
        ),
      ],
      requestedQuestions: 10,
      startedAt: now,
      finishedAt: now,
      saved: false,
      saveError: '磁盘已满',
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          home: TestResultPage(result: result),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('100%'), findsOneWidget);
    expect(find.textContaining('全对'), findsOneWidget);
    expect(find.byKey(const ValueKey('add-wrong-to-book')), findsNothing);
    expect(find.textContaining('没能写入测试历史'), findsOneWidget);
  });
}
