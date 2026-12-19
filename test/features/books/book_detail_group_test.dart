import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/app/di/feature_providers.dart';
import 'package:wordbook/app/di/providers.dart';
import 'package:wordbook/domain/entities/word_book.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/repositories/repositories.dart';
import 'package:wordbook/domain/repositories/study_overview.dart';
import 'package:wordbook/features/books/book_detail_page.dart';

WordItem _item(String id, String word, int unitIndex) {
  final time = DateTime(2026, 12, 18, 9);
  return WordItem(
    id: id,
    wordBookId: 'book_1',
    word: word,
    wordKey: word,
    unitIndex: unitIndex,
    sectionIndex: 0,
    createdAt: time,
    updatedAt: time,
    definitions: [
      WordDefinition(
        id: 'def_$id',
        wordItemId: id,
        text: 'n. 释义',
        source: DefinitionSource.userImport,
        position: 0,
        createdAt: time,
        updatedAt: time,
      ),
    ],
  );
}

/// 词条仓储的假实现：分组目录与按单元分页都返回内存数据。
class _FakeItems implements WordItemRepository {
  _FakeItems(this.items);

  final List<WordItem> items;

  @override
  Future<List<WordUnitSummary>> listUnits(String bookId) async => [
        WordUnitSummary(
          unitIndex: 1,
          title: '第一单元',
          wordCount: 2,
          sections: const [WordSectionSummary(sectionIndex: 0, wordCount: 2)],
        ),
        WordUnitSummary(
          unitIndex: 2,
          title: '第二单元',
          wordCount: 1,
          sections: const [WordSectionSummary(sectionIndex: 1, wordCount: 1)],
        ),
      ];

  @override
  Future<List<WordItem>> pageByUnit(
    String bookId, {
    required int unitIndex,
    int limit = 100,
    int offset = 0,
    DefinitionFilter filter = DefinitionFilter.all,
  }) async =>
      items
          .where((item) => item.unitIndex == unitIndex)
          .skip(offset)
          .take(limit)
          .toList();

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
  Future<WordItem?> findById(String id) async => null;

  @override
  Future<List<WordItem>> dueQueue(
    String bookId, {
    required DateTime now,
    int limit = 100,
  }) async =>
      const [];

  @override
  Future<List<WordItem>> newQueue(String bookId, {int limit = 20}) async =>
      const [];

  @override
  Future<List<WordItem>> wrongWords(String bookId, {int limit = 100}) async =>
      const [];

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
  Future<void> updateDefinition({
    required String wordItemId,
    required String text,
    required String definitionId,
  }) async {}

  @override
  Future<void> addDefinition({
    required String wordItemId,
    required String text,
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

void main() {
  testWidgets('词书详情：按单元折叠分组，显示每单元词数，展开才出现词条', (tester) async {
    final items = [
      _item('w1', 'abandon', 1),
      _item('w2', 'ability', 1),
      _item('w3', 'accent', 2),
    ];
    final book = WordBook(
      id: 'book_1',
      name: '分组词书',
      createdAt: DateTime(2026, 12, 18, 9),
      updatedAt: DateTime(2026, 12, 18, 9),
    );
    final overview = BookOverview(
      book: book,
      stats: const BookStats(total: 3, learned: 0, dueToday: 0, mastered: 0),
      learnedTodayNew: 0,
      reviewedToday: 0,
      wrongCount: 0,
      userDefinitionWords: 3,
      dictDefinitionWords: 0,
      missingDefinitionWords: 0,
      totalReviews: 0,
      correctReviews: 0,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bookOverviewProvider('book_1').overrideWith((ref) async => overview),
          wordItemRepositoryProvider.overrideWithValue(_FakeItems(items)),
          appSettingsProvider.overrideWith(
            (ref) async => const AppSettingsSnapshot(boldMode: BoldMode.source),
          ),
        ],
        child: const MaterialApp(
          home: BookDetailPage(bookId: 'book_1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 两个单元标题与词数
    expect(find.text('第一单元'), findsOneWidget);
    expect(find.text('第二单元'), findsOneWidget);
    expect(find.text('2 词'), findsOneWidget);
    expect(find.text('1 词'), findsOneWidget);

    // 默认只展开第一个单元：第二个单元的词条不渲染
    expect(find.text('abandon'), findsOneWidget);
    expect(find.text('accent'), findsNothing);

    await tester.tap(find.text('第二单元'));
    await tester.pumpAndSettle();
    expect(find.text('accent'), findsOneWidget);
  });

  testWidgets('词书详情：每条词有朗读按钮；新词学完提示去计划页且本页不再改上限', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final items = [_item('w1', 'abandon', 1)];
    final book = WordBook(
      id: 'book_1',
      name: '限额词书',
      dailyNewLimit: 20,
      createdAt: DateTime(2026, 12, 18, 9),
      updatedAt: DateTime(2026, 12, 18, 9),
    );
    final overview = BookOverview(
      book: book,
      stats: const BookStats(total: 1, learned: 0, dueToday: 0, mastered: 0),
      learnedTodayNew: 20,
      reviewedToday: 0,
      wrongCount: 0,
      userDefinitionWords: 1,
      dictDefinitionWords: 0,
      missingDefinitionWords: 0,
      totalReviews: 0,
      correctReviews: 0,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bookOverviewProvider('book_1').overrideWith((ref) async => overview),
          wordItemRepositoryProvider.overrideWithValue(_FakeItems(items)),
          appSettingsProvider.overrideWith(
            (ref) async => const AppSettingsSnapshot(boldMode: BoldMode.source),
          ),
        ],
        child: const MaterialApp(home: BookDetailPage(bookId: 'book_1')),
      ),
    );
    await tester.pumpAndSettle();

    // 默认展开第一个单元，词条行的喇叭可见
    expect(find.byIcon(Icons.volume_up_outlined), findsWidgets);
    expect(find.text('今日新词已学完，去计划页调整'), findsOneWidget);
    expect(find.text('去计划页'), findsOneWidget);
    // 0.11：本页不再提供改上限入口
    expect(find.textContaining('上限 '), findsNothing);
  });
}
