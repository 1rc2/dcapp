import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/app/di/feature_providers.dart';
import 'package:wordbook/app/di/providers.dart';
import 'package:wordbook/core/failure.dart';
import 'package:wordbook/domain/entities/word_book.dart';
import 'package:wordbook/domain/library/official_library.dart';
import 'package:wordbook/domain/repositories/repositories.dart';
import 'package:wordbook/domain/repositories/study_overview.dart';
import 'package:wordbook/features/bootstrap/database_error_page.dart';
import 'package:wordbook/features/books/books_page.dart';
import 'package:wordbook/features/common/app_theme.dart';
import 'package:wordbook/features/library/book_library_page.dart';
import 'package:wordbook/features/stats/stats_page.dart';

void main() {
  testWidgets('词书空态：给出导入与新建两条路径', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          booksOverviewProvider.overrideWith(
            (ref) async => const <BookOverview>[],
          ),
        ],
        child: MaterialApp(theme: AppTheme.light(), home: const BooksPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有词书'), findsOneWidget);
    expect(find.text('导入词书'), findsOneWidget);
    expect(find.text('从词书库添加'), findsOneWidget);
    expect(find.text('新建空白词书'), findsOneWidget);
    expect(find.textContaining('不需要联网，也不需要 AI'), findsOneWidget);
  });

  testWidgets('词书库：三态卡片与重叠提示可见', (tester) async {
    final cards = [
      const OfficialBookSummary(
        id: 'official_cet4',
        title: '四级核心',
        tagRule: 'cet4',
        sortOrder: 1,
        wordCount: 3849,
        license: 'MIT',
        source: 'ECDICT',
        status: OfficialBookStatus.notAdded,
        coreWordCount: 1155,
      ),
      const OfficialBookSummary(
        id: 'official_cet6',
        title: '六级核心',
        tagRule: 'cet6',
        sortOrder: 2,
        wordCount: 5407,
        license: 'MIT',
        source: 'ECDICT',
        status: OfficialBookStatus.removed,
        userBookId: 'b6',
        learned: 120,
        coreWordCount: 1623,
      ),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          officialBookCardsProvider.overrideWith((ref) async => cards),
          booksOverviewProvider.overrideWith(
            (ref) async => const <BookOverview>[],
          ),
          libraryBooksOverviewProvider.overrideWith(
            (ref) async => [
              _customBook('c1', '我的四级', BookState.active, learned: 30),
              _customBook('c2', '我的雅思', BookState.removed, learned: 88),
            ],
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const BookLibraryPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('四级核心'), findsOneWidget);
    expect(find.text('六级核心'), findsOneWidget);
    // 0.12 词书分层：卡片上同时能看到两版词量，加入时可分别选择。
    expect(find.textContaining('核心 1155 词'), findsWidgets);
    expect(find.textContaining('核心版 1155 词'), findsOneWidget);
    expect(find.textContaining('核心版 1623 词'), findsOneWidget);
    expect(find.text('未添加'), findsWidgets);
    expect(find.text('已移除·进度保留'), findsOneWidget);
    expect(find.text('加入计划'), findsWidgets);
    // 我的词书：计划中可移出，已移出可重新加入（进度保留）。
    expect(find.text('我的四级'), findsOneWidget);
    expect(find.text('我的雅思'), findsOneWidget);
    expect(find.text('已移出'), findsWidgets);
    expect(find.text('移出计划'), findsOneWidget);
    expect(find.text('重新加入'), findsNWidgets(2));
    expect(find.textContaining('ECDICT'), findsWidgets);
    expect(find.text('我的词书'), findsOneWidget);
  });

  testWidgets('统计总览：四项指标与 7 天数据可见', (tester) async {
    final overview = BookOverview(
      book: WordBook(
        id: 'b1',
        name: '考研核心',
        dailyNewLimit: 20,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      ),
      stats: const BookStats(
        total: 100,
        learned: 40,
        dueToday: 6,
        mastered: 20,
      ),
      learnedTodayNew: 9,
      reviewedToday: 12,
      wrongCount: 7,
      userDefinitionWords: 60,
      dictDefinitionWords: 40,
      missingDefinitionWords: 0,
      totalReviews: 80,
      correctReviews: 60,
    );
    final summary = StudySummary(
      books: [overview],
      learnedToday: 12,
      dueToday: 6,
      wrongTotal: 7,
      totalWords: 100,
      streakDays: 3,
      last7Days: const [
        DailyCount(day: '2026-12-10', newWords: 2, reviews: 4, wrong: 1),
        DailyCount(day: '2026-12-11', newWords: 3, reviews: 5, wrong: 0),
        DailyCount(day: '2026-12-12', newWords: 0, reviews: 2, wrong: 0),
        DailyCount(day: '2026-12-13', newWords: 1, reviews: 1, wrong: 0),
        DailyCount(day: '2026-12-14', newWords: 2, reviews: 3, wrong: 1),
        DailyCount(day: '2026-12-15', newWords: 1, reviews: 2, wrong: 0),
        DailyCount(day: '2026-12-16', newWords: 3, reviews: 4, wrong: 1),
      ],
      activeDays: const {'2026-12-10', '2026-12-11', '2026-12-16'},
      totalReviews: 80,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          studySummaryProvider.overrideWith((ref) async => summary),
          ratingCountsProvider.overrideWith(
            (ref) async => {'known': 60, 'fuzzy': 12, 'forgot': 8},
          ),
        ],
        child: MaterialApp(theme: AppTheme.light(), home: const StatsPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('今日新词'), findsOneWidget);
    expect(find.text('9/20'), findsOneWidget);
    expect(find.textContaining('今日已学 12 词'), findsOneWidget);
    expect(find.text('连续打卡'), findsOneWidget);
    expect(find.text('3 天'), findsOneWidget);
    expect(find.text('近 7 天'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('自评分布'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('自评分布'), findsOneWidget);
    expect(find.text('从 0.6 起统计'), findsOneWidget);

    await tester.tap(find.text('分词书'));
    await tester.pumpAndSettle();
    expect(find.text('考研核心'), findsOneWidget);
  });

  testWidgets('数据库阻断页：旧库提示卸载重装', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const DatabaseErrorPage(
            error: DatabaseFailure('检测到开发期旧库（v3）。请卸载重装以使用 v4 基线建库。'),
          ),
        ),
      ),
    );
    expect(find.text('数据库无法使用'), findsOneWidget);
    expect(find.textContaining('卸载重装'), findsWidgets);
    expect(find.text('重试'), findsOneWidget);
  });
}

BookOverview _customBook(
  String id,
  String name,
  BookState state, {
  required int learned,
}) {
  final book = WordBook(
    id: id,
    name: name,
    state: state,
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 1),
  );
  return BookOverview(
    book: book,
    stats: BookStats(total: 100, learned: learned, dueToday: 3, mastered: 4),
    learnedTodayNew: 0,
    reviewedToday: 0,
    wrongCount: 2,
    userDefinitionWords: 0,
    dictDefinitionWords: 100,
    missingDefinitionWords: 0,
    totalReviews: learned,
    correctReviews: learned,
  );
}
