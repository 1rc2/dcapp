import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/app/di/providers.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/domain/entities/word_book.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/repositories/repositories.dart';
import 'package:wordbook/domain/repositories/study_overview.dart';
import 'package:wordbook/domain/study/review_committer.dart';
import 'package:wordbook/domain/study/study_session.dart';
import 'package:wordbook/features/common/app_theme.dart';
import 'package:wordbook/features/quiz/quiz_page.dart';
import 'package:wordbook/platform/tts/speech_service.dart';

class _NoSpeech implements SpeechService {
  @override
  Future<void> apply(SpeechConfig config) async {}

  @override
  Future<SpeechCapability> probe() async => SpeechCapability.unavailable;

  @override
  Future<void> speak(String word) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

class _FakeOverview implements StudyOverviewRepository {
  _FakeOverview(this.book, this.total);

  final WordBook book;
  final int total;

  BookOverview get overview => BookOverview(
        book: book,
        stats: BookStats(total: total, learned: 0, dueToday: 0, mastered: 0),
        learnedTodayNew: 0,
        reviewedToday: 0,
        wrongCount: 0,
        userDefinitionWords: total,
        dictDefinitionWords: 0,
        missingDefinitionWords: 0,
        totalReviews: 0,
        correctReviews: 0,
      );

  @override
  Future<List<BookOverview>> bookOverviews({required DateTime now, bool includeRemoved = false}) async => [overview];

  @override
  Future<BookOverview?> bookOverview(String bookId, {required DateTime now, bool includeRemoved = true}) async => overview;

  @override
  Future<StudySummary> summary({required DateTime now}) async => StudySummary(
        books: [overview],
        learnedToday: 0,
        dueToday: 0,
        wrongTotal: 0,
        totalWords: total,
        streakDays: 0,
        last7Days: const [],
        activeDays: const {},
        totalReviews: 0,
      );

  @override
  Future<void> setDailyNewLimit(String bookId, int limit) async {}

  @override
  Future<void> setDailyReviewLimit(String bookId, int limit) async {}
}

class _FakeItems implements WordItemRepository {
  _FakeItems(this.items);

  final List<WordItem> items;

  @override
  Future<List<WordItem>> dueQueue(String bookId, {required DateTime now, int limit = 100}) async =>
      const [];

  @override
  Future<List<WordItem>> newQueue(String bookId, {int limit = 20}) async => items.take(limit).toList();

  @override
  Future<List<WordItem>> wrongWords(String bookId, {int limit = 100}) async => const [];

  @override
  Future<List<WordItem>> pageByBook(
    String bookId, {
    int limit = 50,
    int offset = 0,
    String? keyword,
    DefinitionFilter filter = DefinitionFilter.all,
  }) async =>
      items;

  @override
  Future<WordItem?> findById(String id) async {
    for (final item in items) {
      if (item.id == id) return item;
    }
    return null;
  }

  @override
  Future<void> addDefinition({required String wordItemId, required String text}) async {}

  @override
  Future<void> updateDefinition({
    required String wordItemId,
    required String text,
    required String definitionId,
  }) async {}

  @override
  Future<void> deleteDefinition(String definitionId) async {}

  @override
  Future<void> updateAfterReview(
    String wordItemId,
    SchedulingState state, {
    required bool correct,
    required DateTime reviewedAt,
  }) async {}

  @override
  Future<void> softDelete(String wordItemId) async {}
}

class _FakeCommitter implements ReviewCommitter {
  final List<bool> calls = [];

  @override
  Future<ReviewCommitOutcome> commitAnswer({
    required StudyCard card,
    required bool correct,
    required Duration elapsed,
    required DateTime reviewedAt,
    bool isNew = false,
    int? qualityOverride,
  }) async {
    calls.add(correct);
    return ReviewCommitOutcome(
      answer: StudyAnswer(
        card: card,
        correct: correct,
        quality: correct ? 4 : 2,
        elapsed: elapsed,
        timing: card.timing,
        reviewedAt: reviewedAt,
      ),
      state: SchedulingState(
        status: correct ? WordStatus.review : WordStatus.learning,
        intervalDays: 1,
        repetitions: correct ? 1 : 0,
        nextReviewAt: reviewedAt.add(const Duration(days: 1)),
      ),
      advanced: true,
    );
  }
}

void main() {
  testWidgets('刷题：4 个选项、答错即揭晓、同题不能再次作答', (tester) async {
    final book = WordBook(
      id: 'book_1',
      name: '测试词书',
      dailyNewLimit: 20,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    final items = [
      for (var i = 0; i < 4; i++)
        WordItem(
          id: 'w$i',
          wordBookId: 'book_1',
          word: 'word$i',
          wordKey: 'word$i',
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 1),
          definitions: [
            WordDefinition(
              id: 'd$i',
              wordItemId: 'w$i',
              text: '释义$i',
              source: DefinitionSource.userImport,
              position: 0,
              createdAt: DateTime(2026, 1, 1),
              updatedAt: DateTime(2026, 1, 1),
            ),
          ],
        ),
    ];
    final committer = _FakeCommitter();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          studyOverviewRepositoryProvider.overrideWithValue(_FakeOverview(book, 4)),
          wordItemRepositoryProvider.overrideWithValue(_FakeItems(items)),
          reviewCommitServiceProvider.overrideWithValue(committer),
          speechServiceProvider.overrideWithValue(_NoSpeech()),
          clockProvider.overrideWithValue(FixedClock(DateTime(2026, 12, 16, 10))),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const QuizPage(bookId: 'book_1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final optionFinder = find.byWidgetPredicate(
      (widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith('option-'),
    );
    expect(optionFinder, findsNWidgets(4));
    expect(find.text('看词选义'), findsOneWidget);
    expect(find.text('word0'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('option-释义1')));
    await tester.pumpAndSettle();

    expect(find.textContaining('答错了'), findsOneWidget);
    expect(find.text('这个词已加入错词本，明天会再出现。'), findsOneWidget);

    // 回归：反馈阶段题面必须还是「已作答的那道题」。
    // 旧实现 session.submit 后游标已前进，题干会变成下一题的词（截图里
    // action 显示成 actor 的释义），而选项和解析仍是本题的。
    expect(find.text('word0'), findsOneWidget);
    // 选项里仍有「释义0」，解析区再显示一次，所以是两处。
    expect(find.text('释义0'), findsNWidgets(2));
    expect(find.text('word1'), findsNothing);

    // 反馈态下再点另一个选项，不会重复判定
    await tester.tap(find.byKey(const ValueKey('option-释义2')));
    await tester.pumpAndSettle();
    expect(committer.calls, [false]);
  });

  testWidgets('同一本书里重复 word_key 的词一局只出一次', (tester) async {
    final book = WordBook(
      id: 'book_1',
      name: '测试词书',
      dailyNewLimit: 20,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    WordItem item(String id, String word) => WordItem(
          id: id,
          wordBookId: 'book_1',
          word: word,
          wordKey: word.toLowerCase(),
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 1),
          definitions: [
            WordDefinition(
              id: 'd_$id',
              wordItemId: id,
              text: '释义 $word',
              source: DefinitionSource.userImport,
              position: 0,
              createdAt: DateTime(2026, 1, 1),
              updatedAt: DateTime(2026, 1, 1),
            ),
          ],
        );
    // 第 5 条是 action 的历史残留，word_key 与第 1 条相同。
    final items = [
      item('a', 'action'),
      item('b', 'actor'),
      item('c', 'actual'),
      item('d', 'behave'),
      item('dup', 'action'),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          studyOverviewRepositoryProvider.overrideWithValue(_FakeOverview(book, 5)),
          wordItemRepositoryProvider.overrideWithValue(_FakeItems(items)),
          reviewCommitServiceProvider.overrideWithValue(_FakeCommitter()),
          speechServiceProvider.overrideWithValue(_NoSpeech()),
          clockProvider.overrideWithValue(FixedClock(DateTime(2026, 12, 16, 10))),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const QuizPage(bookId: 'book_1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('1/4'), findsOneWidget);
    expect(find.text('action'), findsOneWidget);
  });
}
