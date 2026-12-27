import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/app/di/providers.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/domain/content/word_content.dart';
import 'package:wordbook/domain/entities/word_book.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/repositories/repositories.dart';
import 'package:wordbook/domain/repositories/study_overview.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/domain/study/question_policy.dart';
import 'package:wordbook/domain/study/repetition_session.dart';
import 'package:wordbook/domain/study/review_committer.dart';
import 'package:wordbook/domain/study/review_source.dart';
import 'package:wordbook/domain/study/session_progress.dart';
import 'package:wordbook/domain/study/study_session.dart';
import 'package:wordbook/features/common/app_theme.dart';
import 'package:wordbook/features/quiz/quiz_models.dart';
import 'package:wordbook/features/quiz/quiz_page.dart';
import 'package:wordbook/features/quiz/quiz_summary_page.dart';
import 'package:wordbook/platform/tts/speech_service.dart';

class _RecordingSpeech implements SpeechService {
  final List<String> calls = [];
  bool fail = false;

  @override
  Future<void> apply(SpeechConfig config) async {}

  @override
  Future<SpeechCapability> probe() async =>
      const SpeechCapability(available: true, locale: 'en-US');

  @override
  Future<void> speak(String word) async {
    calls.add(word);
    if (fail) throw StateError('tts 播放失败（测试注入）');
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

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

class _FakeContent implements WordContentRepository {
  _FakeContent({this.examples = const {}});

  final Map<String, String> examples;

  @override
  Future<void> ensureSeeded() async {}

  @override
  Future<WordContent> forWord(String wordKey) async => const WordContent();

  @override
  Future<Map<String, WordExample>> firstExamplesFor(
    Iterable<String> wordKeys,
  ) async =>
      {
        for (final key in wordKeys)
          if (examples.containsKey(key))
            key: WordExample(textEn: examples[key]!, textZh: ''),
      };

  @override
  Future<ContentStats> stats() async => ContentStats.empty;
}

/// 内存版断点存储：用于模拟「App 被杀后重新进入刷题」。
class _MemoryProgressStore implements SessionProgressStore {
  final Map<String, SessionProgress> saved = {};

  String _key(String bookId, String mode) => '$bookId::$mode';

  @override
  Future<SessionProgress?> load({
    required String bookId,
    required String mode,
  }) async =>
      saved[_key(bookId, mode)];

  @override
  Future<void> save(SessionProgress progress) async {
    saved[_key(progress.bookId, progress.mode)] = progress;
  }

  @override
  Future<void> clear({required String bookId, required String mode}) async {
    saved.remove(_key(bookId, mode));
  }
}

class _FakeOverview implements StudyOverviewRepository {
  _FakeOverview(this.book, this.total, {this.dueToday = 0, this.learnedTodayNew = 0});

  final WordBook book;
  final int total;
  final int dueToday;
  final int learnedTodayNew;

  BookOverview get overview => BookOverview(
        book: book,
        stats: BookStats(total: total, learned: 0, dueToday: dueToday, mastered: 0),
        learnedTodayNew: learnedTodayNew,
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
  _FakeItems(this.items, {this.dueItems = const []});

  final List<WordItem> items;
  final List<WordItem> dueItems;

  @override
  Future<List<WordItem>> dueQueue(String bookId, {required DateTime now, int limit = 100}) async =>
      dueItems.take(limit).toList();

  @override
  Future<List<WordItem>> newQueue(String bookId, {int limit = 20}) async => items.take(limit).toList();

  @override
  Future<List<WordItem>> wrongWords(String bookId, {int limit = 100}) async => const [];

  @override
  Future<void> setCut(String wordItemId, {required bool cut}) async {}

  @override
  Future<List<WordItem>> cutWords(
    String bookId, {
    int limit = 200,
    int offset = 0,
  }) async =>
      const [];

  @override
  Future<int> cutCount(String bookId) async => 0;

  @override
  Future<void> dismissWrongWord(String wordItemId) async {}

  @override
  Future<List<WordItem>> sampleForTest(
    String bookId, {
    required int limit,
  }) async =>
      items.take(limit).toList();

  @override
  Future<void> markWrongForRetry(String wordItemId) async {}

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
  Future<List<WordUnitSummary>> listUnits(String bookId) async => const [];

  @override
  Future<List<WordItem>> pageByUnit(
    String bookId, {
    required int unitIndex,
    int limit = 100,
    int offset = 0,
    DefinitionFilter filter = DefinitionFilter.all,
  }) async =>
      items.where((item) => item.unitIndex == unitIndex).skip(offset).take(limit).toList();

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

class _FakePreferences implements LearningPreferencesRepository {
  _FakePreferences([this.value = LearningPreferences.defaults]);

  LearningPreferences value;

  @override
  Future<LearningPreferences> load() async => value;

  @override
  Future<void> save(LearningPreferences preferences) async {
    value = preferences;
  }
}

/// 记录每一次结算，用来断言「每词只写一次」与三档口径。
class _FakeCommitter implements ReviewCommitter {
  _FakeCommitter({this.failTimes = 0}) : qValues = [];

  /// 前 N 次结算抛错，用来模拟写库失败后的重试。
  int failTimes;
  int attempts = 0;

  final List<bool> calls = [];
  final List<String> settledWords = [];
  final List<int?> qualities = [];
  final List<String?> sessionIds = [];
  final List<String?> ratings = [];
  final List<int?> qValues;
  final List<bool> usedHints = [];
  final List<int?> ladderIndexes = [];

  @override
  Future<ReviewCommitOutcome> commitAnswer({
    required StudyCard card,
    required bool correct,
    required Duration elapsed,
    required DateTime reviewedAt,
    bool isNew = false,
    int? qualityOverride,
    String? sessionId,
    String? rating,
    int? qValue,
    bool usedHint = false,
    int? ladderIndex,
    ReviewSource source = ReviewSource.study,
  }) async {
    attempts++;
    if (failTimes > 0) {
      failTimes--;
      throw StateError('写库失败（测试注入）');
    }
    calls.add(correct);
    settledWords.add(card.item.id);
    qualities.add(qualityOverride);
    sessionIds.add(sessionId);
    ratings.add(rating);
    qValues.add(qValue);
    usedHints.add(usedHint);
    ladderIndexes.add(ladderIndex);
    return ReviewCommitOutcome(
      answer: StudyAnswer(
        card: card,
        correct: correct,
        quality: qualityOverride ?? (correct ? 4 : 2),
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

WordBook testBook({int dailyNewLimit = 20}) => WordBook(
      id: 'book_1',
      name: '测试词书',
      dailyNewLimit: dailyNewLimit,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );

WordItem testItem(
  String id,
  String word, {
  String? phonetic,
  String? definition,
}) =>
    WordItem(
      id: id,
      wordBookId: 'book_1',
      word: word,
      wordKey: word.toLowerCase(),
      phonetic: phonetic,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      definitions: [
        WordDefinition(
          id: 'd_$id',
          wordItemId: id,
          text: definition ?? '释义 $word',
          source: DefinitionSource.userImport,
          position: 0,
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 1),
        ),
      ],
    );

GoRouter testRouter() => GoRouter(
      initialLocation: '/quiz/book_1',
      routes: [
        GoRoute(
          path: '/quiz/:bookId',
          builder: (context, state) => const QuizPage(bookId: 'book_1'),
        ),
        GoRoute(
          path: '/quiz/:bookId/summary',
          builder: (context, state) =>
              QuizSummaryPage(result: state.extra! as QuizResult),
        ),
        GoRoute(
          path: '/plan',
          builder: (context, state) => const Scaffold(body: Text('计划页')),
        ),
        GoRoute(
          path: '/books/:bookId',
          builder: (context, state) => const Scaffold(body: Text('词书详情')),
        ),
        GoRoute(
          path: '/books',
          builder: (context, state) => const Scaffold(body: Text('词书列表')),
        ),
      ],
    );

Future<(_FakeCommitter, FixedClock)> pumpQuiz(
  WidgetTester tester, {
  required List<WordItem> items,
  List<WordItem> dueItems = const [],
  LearningPreferences preferences = LearningPreferences.defaults,
  ReviewCommitter? committer,
  SpeechService? speech,
  WordBook? book,
  int learnedTodayNew = 0,
  Size viewSize = const Size(900, 2000),
  SessionProgressStore? progressStore,
  Map<String, String> examples = const {},
}) async {
  final fakeCommitter = committer as _FakeCommitter? ?? _FakeCommitter();
  final clock = FixedClock(DateTime(2026, 12, 16, 10));
  // 0.14.1 起反馈「继续」固定在底部操作条；默认仍给大画布跑整局流程，
  // 小屏回归测试通过 viewSize 指定 360×640 / 390×844。
  tester.view.physicalSize = viewSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        studyOverviewRepositoryProvider.overrideWithValue(
          _FakeOverview(
            book ?? testBook(),
            items.length + dueItems.length,
            dueToday: dueItems.length,
            learnedTodayNew: learnedTodayNew,
          ),
        ),
        wordItemRepositoryProvider
            .overrideWithValue(_FakeItems(items, dueItems: dueItems)),
        reviewCommitServiceProvider.overrideWithValue(fakeCommitter),
        speechServiceProvider.overrideWithValue(speech ?? _NoSpeech()),
        clockProvider.overrideWithValue(clock),
        learningPreferencesRepositoryProvider
            .overrideWithValue(_FakePreferences(preferences)),
        wordContentRepositoryProvider
            .overrideWithValue(_FakeContent(examples: examples)),
        sessionProgressStoreProvider
            .overrideWithValue(progressStore ?? _MemoryProgressStore()),
      ],
      child: MaterialApp.router(
        theme: AppTheme.light(),
        routerConfig: testRouter(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (fakeCommitter, clock);
}

Finder optionOf(String text) => find.byKey(ValueKey('option-$text'));

/// 与控制器同一套纯函数生成预期题序（同进程内 hashCode 稳定）。
List<StudyCard> buildExpected(
  List<WordItem> items, {
  bool speechAvailable = false,
  LearningPreferences preferences = LearningPreferences.defaults,
  Map<String, String> examples = const {},
}) =>
    buildRepetitionQueue(
      newWords: items,
      dueWords: const [],
      speechAvailable: speechAvailable,
      preferences: preferences,
      clozeSentences: examples,
    );

/// 按预期题目序列答对当前一题（只 pump 一帧，保留反馈态）。
Future<void> answerCorrectly(WidgetTester tester, StudyCard card) async {
  switch (card.type) {
    case QuestionType.wordToDefinition:
      await tester.tap(optionOf(card.item.primaryDefinition!.text));
    case QuestionType.definitionToWord:
    case QuestionType.listenToDefinition:
      await tester.tap(optionOf(
        card.type == QuestionType.definitionToWord
            ? card.item.word
            : card.item.primaryDefinition!.text,
      ));
    case QuestionType.spelling:
    case QuestionType.listenSpelling:
    case QuestionType.cloze:
      await tester.enterText(find.byType(TextField), card.item.word);
      await tester.tap(find.widgetWithText(FilledButton, '提交'));
    case QuestionType.judge:
      await tester.tap(
        find.byKey(ValueKey(card.judgePairCorrect ? 'judge-true' : 'judge-false')),
      );
    default:
      fail('测试不支持的题型：${card.type}');
  }
  await tester.pump();
}

/// 点「继续」推进（防抖用的是注入时钟，先往前拨 2 秒）。
Future<void> continueNext(WidgetTester tester, FixedClock clock) async {
  clock.advance(const Duration(seconds: 2));
  final button = find.text('继续');
  await tester.scrollUntilVisible(
    button,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.tap(button);
  await tester.pumpAndSettle();
}

/// 0.14.1 小屏回归：在当前选择题里挑一个错误选项作答。
Future<void> answerWrongOption(WidgetTester tester, StudyCard card) async {
  final correct = card.item.primaryDefinition!.text;
  final keys = tester
      .widgetList<KeyedSubtree>(
        find.byWidgetPredicate(
          (widget) =>
              widget.key is ValueKey<String> &&
              (widget.key! as ValueKey<String>).value.startsWith('option-'),
        ),
      )
      .map((widget) => (widget.key! as ValueKey<String>).value)
      .where((key) => key != 'option-$correct')
      .toList();
  expect(keys, isNotEmpty, reason: '至少应有一个错误选项');
  await tester.tap(find.byKey(ValueKey(keys.first)));
  await tester.pump();
}

/// 断言底部「继续」与操作条完整落在视口内（无需滚动即可点到）。
void expectContinueOnScreen(WidgetTester tester, Size size) {
  final continueFinder = find.byKey(const ValueKey('quiz-continue'));
  expect(continueFinder, findsOneWidget);
  final rect = tester.getRect(continueFinder);
  expect(rect.left, greaterThanOrEqualTo(0));
  expect(rect.top, greaterThanOrEqualTo(0));
  expect(rect.right, lessThanOrEqualTo(size.width));
  expect(rect.bottom, lessThanOrEqualTo(size.height));

  final barFinder = find.byKey(const ValueKey('feedback-action-bar'));
  expect(barFinder, findsOneWidget);
  final bar = tester.getRect(barFinder);
  expect(bar.top, greaterThanOrEqualTo(0));
  expect(bar.bottom, lessThanOrEqualTo(size.height));
}

void main() {
  testWidgets('反馈题面不串题；答错只记「忘记」，不出档位按钮', (tester) async {
    final items = [
      for (var i = 0; i < 4; i++) testItem('w$i', 'word$i'),
    ];
    final (committer, _) = await pumpQuiz(tester, items: items);

    // 4 个新词 × 3 次阶梯 = 12 题。
    expect(find.text('第 1/12 题'), findsOneWidget);
    expect(find.text('看词选义'), findsOneWidget);
    expect(find.text('word0'), findsOneWidget);

    await tester.tap(optionOf('释义 word1'));
    await tester.pumpAndSettle();

    // 0.4.3 回归：反馈阶段题面必须还是「已作答的那道题」。
    expect(find.text('word0'), findsNWidgets(2));
    expect(find.text('word1'), findsNothing);
    expect(find.text('答错了。'), findsOneWidget);
    expect(find.byKey(const ValueKey('rating-known')), findsNothing);
    expect(find.byKey(const ValueKey('rating-fuzzy')), findsNothing);
    // 第 1 次出现不结算：不写库、不显示「下次 X 天后」。
    expect(committer.calls, isEmpty);
    expect(find.textContaining('下次'), findsNothing);
    // 答错不结算：本局内回炉，反馈要讲清楚这词还会回来。
    expect(find.textContaining('本局还会再考一次'), findsOneWidget);

    // 反馈态下再点另一个选项，不会重复判定。
    await tester.tap(optionOf('释义 word2'));
    await tester.pumpAndSettle();
    expect(committer.calls, isEmpty);
  });

  testWidgets('答完一局：每词只结算一次，三档全认识 q=4，小结数字一致', (tester) async {
    final items = [
      for (var i = 0; i < 4; i++) testItem('w$i', 'word$i'),
    ];
    final (committer, clock) = await pumpQuiz(tester, items: items);

    final expected = buildExpected(items);
    expect(expected, hasLength(12));

    for (var i = 0; i < expected.length; i++) {
      expect(find.text('第 ${i + 1}/${expected.length} 题'), findsOneWidget);
      await answerCorrectly(tester, expected[i]);
      // 答对后必须先选档位/继续，不再自动跳题。
      expect(find.byKey(const ValueKey('rating-known')), findsOneWidget);
      await continueNext(tester, clock);
    }

    // 12 道题、4 个词：结算只发生 4 次（每词一次），不是 12 次。
    expect(committer.settledWords, hasLength(4));
    expect(committer.settledWords.toSet(), {'w0', 'w1', 'w2', 'w3'});
    expect(committer.qualities.every((q) => q == 4), isTrue);
    expect(committer.ratings.every((rating) => rating == 'known'), isTrue);
    expect(committer.sessionIds.toSet(), hasLength(1));

    // 小结：词数 · 题数 · 正确率 + 三档分布。
    expect(find.text('4 个词 · 12 道题 · 正确率 100%'), findsOneWidget);
    expect(find.text('认识 12 · 模糊 0 · 忘记 0'), findsOneWidget);
  });

  testWidgets('预选不覆盖用户改选：快速答对后改【模糊】→ 该词结算 q=3', (tester) async {
    final items = [testItem('w0', 'abandon')];
    final (committer, clock) = await pumpQuiz(tester, items: items);

    // 第 1 次出现：答对后由【认识】改为【模糊】。
    await tester.enterText(find.byType(TextField), 'abandon');
    await tester.tap(find.widgetWithText(FilledButton, '提交'));
    await tester.pump();
    expect(find.byKey(const ValueKey('rating-known')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('rating-fuzzy')));
    await tester.pump();
    await continueNext(tester, clock);

    // 后两次保持预选【认识】。
    for (var i = 0; i < 2; i++) {
      await tester.enterText(find.byType(TextField), 'abandon');
      await tester.tap(find.widgetWithText(FilledButton, '提交'));
      await tester.pump();
      await continueNext(tester, clock);
    }

    // 同一词多次出现取最差档：有模糊无忘记 → q=3。
    expect(committer.qualities, [3]);
    expect(committer.ratings, ['fuzzy']);
    expect(find.text('认识 2 · 模糊 1 · 忘记 0'), findsOneWidget);
  });

  testWidgets('题量 ≥ 20 时显示按词的副进度', (tester) async {
    final items = [
      for (var i = 0; i < 7; i++) testItem('w$i', 'word$i'),
    ];
    await pumpQuiz(tester, items: items);

    expect(find.text('第 1/21 题'), findsOneWidget);
    expect(find.text('0/7 词'), findsOneWidget);
  });

  testWidgets('词量不足选项数降级判断题，并给出对/错按钮', (tester) async {
    final items = [
      for (var i = 0; i < 3; i++) testItem('w$i', 'word$i'),
    ];
    await pumpQuiz(tester, items: items);

    final expected = buildExpected(items);
    expect(expected.every((card) => card.type == QuestionType.judge), isTrue);

    expect(find.text('判断配对'), findsOneWidget);
    expect(find.byKey(const ValueKey('judge-true')), findsOneWidget);

    await answerCorrectly(tester, expected.first);
    expect(find.byKey(const ValueKey('rating-known')), findsOneWidget);
    expect(find.byKey(const ValueKey('rating-fuzzy')), findsOneWidget);
  });

  testWidgets('拼写提示按需触发：默认不出，点了才提示且本词最高记【模糊】', (tester) async {
    final items = [testItem('w0', 'abandon')];
    final (committer, clock) = await pumpQuiz(
      tester,
      items: items,
      preferences: const LearningPreferences(spellHint: true),
    );

    // 默认不显示提示内容，只给一个「提示」按钮。
    expect(find.textContaining('首字母'), findsNothing);
    expect(find.byKey(const ValueKey('spelling-hint-button')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('spelling-hint-button')));
    await tester.pump();
    expect(find.byKey(const ValueKey('spelling-hint-text')), findsOneWidget);
    expect(find.textContaining('首字母 a'), findsOneWidget);
    expect(find.textContaining('7 个字母'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'abandon');
    await tester.tap(find.widgetWithText(FilledButton, '提交'));
    await tester.pump();
    expect(find.textContaining('本局用过提示'), findsOneWidget);
    // 用了提示：「认识」不可点，只能记模糊。
    expect(
      tester.widget<InkWell>(
        find.descendant(
          of: find.byKey(const ValueKey('rating-known')),
          matching: find.byType(InkWell),
        ),
      ).onTap,
      isNull,
    );

    await continueNext(tester, clock);
    for (var i = 0; i < 2; i++) {
      await tester.enterText(find.byType(TextField), 'abandon');
      await tester.tap(find.widgetWithText(FilledButton, '提交'));
      await tester.pump();
      await continueNext(tester, clock);
    }
    // 用提示的拼写最高按模糊算，即使全对也只给 q=3。
    expect(committer.qualities, [3]);
    expect(committer.usedHints, [true]);
  });

  testWidgets('拼写提示不点：拼对可以正常记【认识】q=4', (tester) async {
    final items = [testItem('w0', 'abandon')];
    final (committer, clock) = await pumpQuiz(
      tester,
      items: items,
      preferences: const LearningPreferences(spellHint: true),
    );

    expect(find.byKey(const ValueKey('spelling-hint-button')), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.enterText(find.byType(TextField), 'abandon');
      await tester.tap(find.widgetWithText(FilledButton, '提交'));
      await tester.pump();
      await continueNext(tester, clock);
    }
    expect(committer.qualities, [4]);
    expect(committer.usedHints, [false]);
    expect(committer.ratings, ['known']);
  });

  testWidgets('拼写只差连字符/空格写法：判对但记【模糊】', (tester) async {
    final items = [testItem('w0', 'well-known')];
    final (committer, clock) = await pumpQuiz(tester, items: items);

    await tester.enterText(find.byType(TextField), 'well known');
    await tester.tap(find.widgetWithText(FilledButton, '提交'));
    await tester.pump();
    expect(find.byKey(const ValueKey('spelling-format-mismatch')), findsOneWidget);
    expect(find.textContaining('答对了'), findsOneWidget);
    await continueNext(tester, clock);

    for (var i = 0; i < 2; i++) {
      await tester.enterText(find.byType(TextField), 'well-known');
      await tester.tap(find.widgetWithText(FilledButton, '提交'));
      await tester.pump();
      await continueNext(tester, clock);
    }
    expect(committer.qualities, [3]);
    expect(committer.ratings, ['fuzzy']);
  });

  testWidgets('今天只复习：当天不出新词，次日自动恢复（AC-2331/2332）', (tester) async {
    final newItems = [
      for (var i = 0; i < 4; i++) testItem('n$i', 'new$i'),
    ];
    final dueItems = [
      for (var i = 0; i < 4; i++) testItem('d$i', 'due$i'),
    ];

    await pumpQuiz(
      tester,
      items: newItems,
      dueItems: dueItems,
      preferences: const LearningPreferences(
        todayNewOverride: 0,
        overrideDate: '2026-12-16',
      ),
    );
    // 只复习：4 个到期词 × 2 次 = 8 题。
    expect(find.text('第 1/8 题'), findsOneWidget);

    // 次日：override_date 不是今天，自动恢复新词（4×3 + 4×2 = 20 题）。
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpQuiz(
      tester,
      items: newItems,
      dueItems: dueItems,
      preferences: const LearningPreferences(
        todayNewOverride: 0,
        overrideDate: '2026-12-15',
      ),
    );
    expect(find.text('第 1/20 题'), findsOneWidget);
  });

  // 偏好里的今日新词覆盖值是「所有词书配额之和」，
  // 开局必须按当前这本词书自己的上限收敛，否则一本小书会被塞进全部新词。
  testWidgets('恢复新词按当前词书上限收敛：2 词上限就只出 2 个新词', (tester) async {
    final items = [
      for (var i = 0; i < 5; i++) testItem('w$i', 'word$i'),
    ];
    await pumpQuiz(
      tester,
      items: items,
      book: testBook(dailyNewLimit: 2),
      preferences: const LearningPreferences(
        todayNewOverride: 40,
        overrideDate: '2026-12-16',
      ),
    );
    // 2 个新词 × 3 次阶梯 = 6 题，而不是 5 个词 × 3 = 15 题。
    expect(find.text('第 1/6 题'), findsOneWidget);
  });

  testWidgets('拼写判分：忽略大小写与首尾空格，错一个字母算错', (tester) async {
    final items = [testItem('w0', 'abandon')];
    final (committer, clock) = await pumpQuiz(tester, items: items);

    await tester.enterText(find.byType(TextField), '  ABANDON ');
    await tester.tap(find.widgetWithText(FilledButton, '提交'));
    await tester.pump();
    expect(find.text('答对了 · 本局还会再考一次'), findsOneWidget);
    await continueNext(tester, clock);

    // 错 1 个字母 → 判错（P0 不做模糊判分）。
    await tester.enterText(find.byType(TextField), 'abando');
    await tester.tap(find.widgetWithText(FilledButton, '提交'));
    await tester.pump();
    expect(find.text('答错了。'), findsOneWidget);
    expect(find.textContaining('你写的是「abando'), findsOneWidget);
    expect(committer.calls, isEmpty);
  });

  testWidgets('结算写库失败：保留这次结算，点「重试提交」补写且只写一次', (tester) async {
    final items = [testItem('w0', 'abandon')];
    // 第一次失败后控制器会自动补写一次，所以这里注入两次失败，
    // 才能停在反馈页让用户看到「重试提交」。
    final flaky = _FakeCommitter(failTimes: 2);
    final (committer, clock) = await pumpQuiz(
      tester,
      items: items,
      committer: flaky,
    );
    final expected = buildExpected(items);
    expect(expected, hasLength(3));

    // 前两次出现不结算，第三次出现才结算：在这里注入写库失败。
    for (var i = 0; i < expected.length; i++) {
      await answerCorrectly(tester, expected[i]);
      if (i < expected.length - 1) {
        await continueNext(tester, clock);
      } else {
        clock.advance(const Duration(seconds: 2));
        await tester.tap(find.text('继续'));
        await tester.pumpAndSettle();
      }
    }

    // 失败后停在反馈页：错误可见、这次结算没有写进库。
    expect(find.text('重试提交'), findsOneWidget);
    expect(find.textContaining('没写进本地库'), findsOneWidget);
    expect(committer.settledWords, isEmpty);
    expect(committer.attempts, 2);

    await tester.tap(find.text('重试提交'));
    await tester.pumpAndSettle();
    expect(committer.settledWords, ['w0']);
    expect(committer.attempts, 3);
    expect(find.text('重试提交'), findsNothing);

    // 补写成功后继续：正常进入小结，数字仍是 1 个词。
    await continueNext(tester, clock);
    expect(find.textContaining('1 个词'), findsOneWidget);
  });

  testWidgets('题面喇叭：可重播，不换题、不提交、不改计时', (tester) async {
    final items = [testItem('w0', 'abandon')];
    final speech = _RecordingSpeech();
    final (committer, _) = await pumpQuiz(
      tester,
      items: items,
      speech: speech,
      preferences: LearningPreferences.defaults.copyWith(autoPron: AutoPron.off),
    );

    // 进入题目仍按偏好自动播一次（这里偏好为关，所以先手动点）
    final speaker = find.byIcon(Icons.volume_up_outlined);
    expect(speaker, findsOneWidget);
    final before = speech.calls.length;
    await tester.tap(speaker);
    await tester.pump();
    expect(speech.calls.length, before + 1);
    expect(speech.calls.last, 'abandon');

    // 重播不换题、不提交结算
    expect(find.text('释义 abandon'), findsOneWidget);
    expect(committer.attempts, 0);
  });

  testWidgets('重播失败：不弹错误，按语音不可用降级并收起喇叭', (tester) async {
    final items = [testItem('w0', 'abandon')];
    final speech = _RecordingSpeech();
    await pumpQuiz(
      tester,
      items: items,
      speech: speech,
      preferences: LearningPreferences.defaults.copyWith(autoPron: AutoPron.off),
    );

    speech.fail = true;
    await tester.tap(find.byIcon(Icons.volume_up_outlined));
    await tester.pumpAndSettle();

    expect(find.textContaining('语音播放失败'), findsOneWidget);
    expect(find.byIcon(Icons.volume_up_outlined), findsNothing);
    // 题面仍在，答题不受影响
    expect(find.text('释义 abandon'), findsOneWidget);
  });

  testWidgets('反馈态仍能重播当前词', (tester) async {
    final items = [testItem('w0', 'abandon')];
    final speech = _RecordingSpeech();
    final expected = buildExpected(
      items,
      speechAvailable: true,
      preferences: LearningPreferences.defaults.copyWith(autoPron: AutoPron.off),
    );
    final (_, _) = await pumpQuiz(
      tester,
      items: items,
      speech: speech,
      preferences: LearningPreferences.defaults.copyWith(autoPron: AutoPron.off),
    );

    // 单词语料池 → 拼写题：随便写错，进入反馈态
    expect(expected.first.type, QuestionType.spelling);
    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.tap(find.widgetWithText(FilledButton, '提交'));
    await tester.pump();

    expect(find.text('答错了。'), findsOneWidget);
    final before = speech.calls.length;
    final speaker = find.byIcon(Icons.volume_up_outlined);
    expect(speaker, findsOneWidget);
    await tester.tap(speaker);
    await tester.pump();
    expect(speech.calls.length, before + 1);
  });

  testWidgets('今日新词已学完：错误页提示去计划页调整并可跳转', (tester) async {
    await pumpQuiz(
      tester,
      items: [testItem('w0', 'abandon')],
      book: testBook(dailyNewLimit: 0),
    );

    expect(find.text('今日新词已学完'), findsOneWidget);
    expect(find.text('今日新词已学完，去计划页调整。'), findsOneWidget);
    await tester.tap(find.text('去计划页调整'));
    await tester.pumpAndSettle();
    expect(find.text('计划页'), findsOneWidget);
  });

  // 0.14.1 反馈区布局回归：360×640 与 390×844 上「继续」必须一屏可见。
  for (final size in const <Size>[Size(360, 640), Size(390, 844)]) {
    final label = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('小屏 $label：答错后不滚动即可点「继续」', (tester) async {
      final items = [for (var i = 0; i < 5; i++) testItem('w$i', 'word$i')];
      final (_, clock) = await pumpQuiz(tester, items: items, viewSize: size);
      final expected = buildExpected(items);

      await answerWrongOption(tester, expected.first);
      await tester.pump();

      expect(find.text('答错了。'), findsOneWidget);
      // 答错只留「继续」，不出现档位按钮。
      expect(find.byKey(const ValueKey('rating-known')), findsNothing);
      expect(find.byKey(const ValueKey('rating-fuzzy')), findsNothing);
      expectContinueOnScreen(tester, size);

      // 不做任何滚动，直接点固定操作条上的「继续」。
      clock.advance(const Duration(seconds: 2));
      await tester.tap(find.byKey(const ValueKey('quiz-continue')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('feedback-action-bar')), findsNothing);
      expect(find.text('第 2/15 题'), findsOneWidget);
    });

    testWidgets('小屏 $label：答对后档位与「继续」同屏可点', (tester) async {
      final items = [for (var i = 0; i < 5; i++) testItem('w$i', 'word$i')];
      final (_, clock) = await pumpQuiz(tester, items: items, viewSize: size);
      final expected = buildExpected(items);

      await answerCorrectly(tester, expected.first);
      await tester.pump();

      expect(find.byKey(const ValueKey('rating-known')), findsOneWidget);
      expect(find.byKey(const ValueKey('rating-fuzzy')), findsOneWidget);
      expectContinueOnScreen(tester, size);

      clock.advance(const Duration(seconds: 2));
      await tester.tap(find.byKey(const ValueKey('quiz-continue')));
      await tester.pumpAndSettle();
      expect(find.text('第 2/15 题'), findsOneWidget);
    });

    testWidgets('小屏 $label：100 字以上长释义也不顶走「继续」', (tester) async {
      final longDefinition = 'n. ${'很长的释义内容' * 20}';
      final items = [
        testItem('w0', 'word0', definition: longDefinition),
        for (var i = 1; i < 5; i++) testItem('w$i', 'word$i'),
      ];
      final (_, clock) = await pumpQuiz(tester, items: items, viewSize: size);
      final expected = buildExpected(items);

      await answerWrongOption(tester, expected.first);
      await tester.pump();

      expectContinueOnScreen(tester, size);
      clock.advance(const Duration(seconds: 2));
      await tester.tap(find.byKey(const ValueKey('quiz-continue')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('feedback-action-bar')), findsNothing);
    });
  }

  testWidgets('断点续做：冷启动从下一题继续，已结算的词不重复结算', (tester) async {
    final store = _MemoryProgressStore();
    final items = [for (var i = 0; i < 4; i++) testItem('w$i', 'word$i')];
    final committer = _FakeCommitter();
    final (_, clock) = await pumpQuiz(
      tester,
      items: items,
      committer: committer,
      progressStore: store,
    );
    final expected = buildExpected(items);

    // 答 9 题：此时 w0 的第 3 次出现刚好结算一次，其它词还未结算。
    for (var i = 0; i < 9; i++) {
      await answerCorrectly(tester, expected[i]);
      await continueNext(tester, clock);
    }
    expect(committer.settledWords, ['w0']);
    expect(store.saved, isNotEmpty, reason: '中途进度要落盘');

    // 模拟 App 被杀后重新进入刷题页。
    final (_, clock2) = await pumpQuiz(
      tester,
      items: items,
      committer: committer,
      progressStore: store,
    );
    expect(find.byKey(const ValueKey('resume-notice')), findsOneWidget);
    expect(find.text('第 10/${expected.length} 题'), findsOneWidget);

    for (var i = 9; i < expected.length; i++) {
      expect(find.text('第 ${i + 1}/${expected.length} 题'), findsOneWidget);
      await answerCorrectly(tester, expected[i]);
      await continueNext(tester, clock2);
    }

    // 4 个词各结算一次：w0 没有因为恢复而重复结算。
    expect(committer.settledWords, hasLength(4));
    expect(committer.settledWords.toSet(), {'w0', 'w1', 'w2', 'w3'});
    expect(committer.sessionIds.toSet(), hasLength(1));
    // 正常答完：断点记录要清掉，下一次是全新一局。
    expect(store.saved, isEmpty);
  });

  testWidgets('例句填空：题面挖空、离线判分，缺例句的词不出填空', (tester) async {
    final items = [
      testItem('w0', 'abandon'),
      testItem('w1', 'absorb'),
      testItem('w2', 'word2'),
      testItem('w3', 'word3'),
    ];
    final examples = {'absorb': 'Please absorb the water.'};
    final (committer, clock) = await pumpQuiz(
      tester,
      items: items,
      examples: examples,
    );
    final expected = buildExpected(items, examples: examples);
    final clozeCards =
        expected.where((card) => card.type == QuestionType.cloze).toList();
    expect(clozeCards, hasLength(1), reason: '例句只够一个词，且每词只排一张');
    expect(clozeCards.single.item.id, 'w1');

    for (var i = 0; i < expected.length; i++) {
      if (expected[i].type == QuestionType.cloze) {
        expect(find.text('补全例句里缺少的单词'), findsOneWidget);
        expect(find.textContaining('______'), findsOneWidget);
      }
      await answerCorrectly(tester, expected[i]);
      if (expected[i].type == QuestionType.cloze) {
        expect(find.byKey(const ValueKey('cloze-source')), findsOneWidget);
      }
      await continueNext(tester, clock);
    }
    expect(committer.settledWords.toSet(), {'w0', 'w1', 'w2', 'w3'});
    expect(committer.qualities.every((q) => q == 4), isTrue);
  });

  testWidgets('无 AI 配置：造句/中译英自动跳过并说明原因，主流程照常走完', (tester) async {
    final preferences = LearningPreferences.defaults.copyWith(
      spell: false,
      cloze: false,
      sentenceMaking: true,
      translation: true,
    );
    final items = [for (var i = 0; i < 4; i++) testItem('w$i', 'word$i')];
    final (committer, clock) = await pumpQuiz(
      tester,
      items: items,
      preferences: preferences,
    );

    expect(find.byKey(const ValueKey('ai-notice')), findsOneWidget);
    final expected = buildExpected(
      items,
      preferences: preferences.withoutAiQuestionTypes(),
    );
    expect(
      expected.any(
        (card) =>
            card.type == QuestionType.sentenceMaking ||
            card.type == QuestionType.translation,
      ),
      isFalse,
    );

    for (var i = 0; i < expected.length; i++) {
      expect(find.text('造句'), findsNothing);
      expect(find.text('中译英'), findsNothing);
      await answerCorrectly(tester, expected[i]);
      await continueNext(tester, clock);
    }
    expect(committer.settledWords.toSet(), {'w0', 'w1', 'w2', 'w3'});
  });
}
