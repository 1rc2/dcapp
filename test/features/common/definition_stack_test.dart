import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/features/common/definition_stack.dart';

void main() {
  WordItem item() => WordItem(
        id: 'w1',
        wordBookId: 'b1',
        word: 'abandon',
        wordKey: 'abandon',
        phonetic: 'əˈbændən',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        definitions: [
          WordDefinition(
            id: 'd1',
            wordItemId: 'w1',
            text: 'v.放弃',
            source: DefinitionSource.userImport,
            position: 0,
            createdAt: DateTime(2026, 1, 1),
            updatedAt: DateTime(2026, 1, 1),
          ),
          WordDefinition(
            id: 'd2',
            wordItemId: 'w1',
            text: 'v.抛弃；放弃',
            source: DefinitionSource.localDict,
            position: 0,
            createdAt: DateTime(2026, 1, 2),
            updatedAt: DateTime(2026, 1, 2),
          ),
        ],
      );

  Future<void> pump(WidgetTester tester, BoldMode mode) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DefinitionStack(item: item(), boldMode: mode),
        ),
      ),
    );
  }

  testWidgets('用户释义在上并加粗，词库释义在下不加粗，来源标签可见', (tester) async {
    await pump(tester, BoldMode.source);
    final user = tester.widget<Text>(find.text('v.放弃'));
    final dict = tester.widget<Text>(find.text('v.抛弃；放弃'));
    expect(user.style?.fontWeight, FontWeight.w700);
    expect(dict.style?.fontWeight, FontWeight.w400);
    expect(tester.getTopLeft(find.text('v.放弃')).dy, lessThan(tester.getTopLeft(find.text('v.抛弃；放弃')).dy));
    expect(find.text('我导入'), findsOneWidget);
    expect(find.text('内置词库'), findsOneWidget);
  });

  testWidgets('关闭加粗：顺序不变、标签仍在、字号仍有层级', (tester) async {
    await pump(tester, BoldMode.off);
    final user = tester.widget<Text>(find.text('v.放弃'));
    final dict = tester.widget<Text>(find.text('v.抛弃；放弃'));
    expect(user.style?.fontWeight, FontWeight.w400);
    expect(dict.style?.fontWeight, FontWeight.w400);
    expect(user.style?.fontSize, 15);
    expect(dict.style?.fontSize, 13);
    expect(find.text('我导入'), findsOneWidget);
  });

  testWidgets('反转：词库释义加粗、用户释义不加粗，顺序不变', (tester) async {
    await pump(tester, BoldMode.invert);
    final user = tester.widget<Text>(find.text('v.放弃'));
    final dict = tester.widget<Text>(find.text('v.抛弃；放弃'));
    expect(user.style?.fontWeight, FontWeight.w400);
    expect(dict.style?.fontWeight, FontWeight.w700);
    expect(tester.getTopLeft(find.text('v.放弃')).dy, lessThan(tester.getTopLeft(find.text('v.抛弃；放弃')).dy));
  });

  testWidgets('缺失释义：红字提示且可编辑', (tester) async {
    var edited = false;
    final missing = WordItem(
      id: 'w2',
      wordBookId: 'b1',
      word: 'ability',
      wordKey: 'ability',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DefinitionStack(
            item: missing,
            boldMode: BoldMode.source,
            onEdit: () => edited = true,
          ),
        ),
      ),
    );
    expect(find.text('释义缺失，请手动编辑'), findsOneWidget);
    await tester.tap(find.text('编辑'));
    expect(edited, isTrue);
  });
}
