import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/app/di/providers.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/domain/entities/word_book.dart';
import 'package:wordbook/domain/repositories/repositories.dart';
import 'package:wordbook/features/books/create_book_dialog.dart';

class _FakeBooks implements WordBookRepository {
  WordBook? created;

  @override
  Future<WordBook> create({
    required String name,
    String? description,
    int dailyNewLimit = 20,
  }) async {
    final book = WordBook(
      id: 'book_1',
      name: name,
      description: description,
      dailyNewLimit: dailyNewLimit,
      createdAt: DateTime(2026, 12, 16),
      updatedAt: DateTime(2026, 12, 16),
    );
    created = book;
    return book;
  }

  @override
  Future<WordBook?> findById(String id) async => created;

  @override
  Future<List<WordBook>> listBooks({bool includeDeleted = false}) async =>
      created == null ? const [] : [created!];

  @override
  Future<void> rename(String id, String name) async {}

  @override
  Future<void> softDelete(String id) async {}

  @override
  Future<void> setPlanState(String id, {required bool inPlan}) async {}

  @override
  Future<BookStats> stats(String bookId) async =>
      const BookStats(total: 0, learned: 0, dueToday: 0, mastered: 0);
}

void main() {
  testWidgets('新建词书：空名称、重名拦截，成功后写入默认 20', (tester) async {
    final books = _FakeBooks();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          wordBookRepositoryProvider.overrideWithValue(books),
          clockProvider.overrideWithValue(
            FixedClock(DateTime(2026, 12, 16, 10)),
          ),
          idGeneratorProvider.overrideWithValue(SequentialIdGenerator('book')),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) =>
                        const CreateBookDialog(existingNames: ['考研核心']),
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    final field = find.byType(TextField);
    await tester.enterText(field, '  ');
    await tester.tap(find.text('创建'));
    await tester.pump();
    expect(find.text('给词书起个名字吧'), findsOneWidget);

    await tester.enterText(field, '考研核心');
    await tester.tap(find.text('创建'));
    await tester.pump();
    expect(find.text('已经有同名词书了，换个名字或直接导入到那本'), findsOneWidget);

    await tester.enterText(field, '考研核心2');
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(books.created?.name, '考研核心2');
    expect(books.created?.dailyNewLimit, 20);
  });
}
