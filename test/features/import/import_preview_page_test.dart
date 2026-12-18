import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/import/import_models.dart';
import 'package:wordbook/features/common/app_theme.dart';
import 'package:wordbook/features/import/import_flow_args.dart';
import 'package:wordbook/features/import/import_preview_page.dart';

void main() {
  testWidgets('预览统计与跳过条数：内部重复保留、书内重复默认跳过', (tester) async {
    final preview = ImportPreview(
      mode: ImportMode.paste,
      encoding: TextEncodingKind.utf8,
      delimiter: ImportDelimiter.pipe,
      rows: const [
        PreviewRow(
          line: 1,
          word: 'abandon',
          wordKey: 'abandon',
          definition: 'v.放弃',
          definitionSource: DefinitionSource.userImport,
        ),
        PreviewRow(
          line: 2,
          word: 'ability',
          wordKey: 'ability',
          definition: 'n.能力',
          definitionSource: DefinitionSource.localDict,
        ),
        PreviewRow(line: 3, word: 'absorb', wordKey: 'absorb'),
        PreviewRow(
          line: 4,
          word: 'abandon',
          wordKey: 'abandon',
          definition: 'v.抛弃',
          definitionSource: DefinitionSource.userImport,
          duplicateInBook: true,
          selected: false,
        ),
        PreviewRow(
          line: 5,
          word: '',
          wordKey: '',
          issues: [
            RowIssue(
              line: 5,
              code: ImportIssueCode.emptyWord,
              message: '单词列为空',
              raw: '|v.错误',
            ),
          ],
        ),
      ],
      issues: const [],
      stats: const ImportStats(
        totalRows: 5,
        importableRows: 3,
        userDefinitions: 1,
        missingDefinitions: 1,
        duplicateInBatch: 0,
        duplicateInBook: 1,
        errorRows: 1,
        skippedEmptyRows: 0,
      ),
      fileName: null,
      headerSkipped: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          home: ImportPreviewPage(
            args: ImportPreviewArgs(
              preview: preview,
              bookId: 'book_1',
              bookName: '考研核心',
              existingWords: 100,
            ),
          ),
        ),
      ),
    );

    expect(find.textContaining('共 5 条 · 我的释义 1 · 词库补全 1 · 缺失 1 · 重复 0'), findsOneWidget);
    expect(find.textContaining('与词书已有词重复 1 条'), findsOneWidget);
    expect(find.text('确认导入 3 条'), findsOneWidget);
    expect(find.text('这一行不会被导入。'), findsOneWidget);
    expect(find.text('第 5 行'), findsOneWidget);
  });

  testWidgets('PDF：识别条数与页眉不一致时顶部黄条提示', (tester) async {
    final preview = ImportPreview(
      mode: ImportMode.pdf,
      encoding: TextEncodingKind.pdf,
      delimiter: ImportDelimiter.none,
      rows: const [
        PreviewRow(
          line: 1,
          word: 'ambition',
          wordKey: 'ambition',
          definition: 'n.野心',
          definitionSource: DefinitionSource.userImport,
          unitTitle: 'U1',
        ),
        PreviewRow(
          line: 2,
          word: 'act',
          wordKey: 'act',
          definition: 'v.行动',
          definitionSource: DefinitionSource.userImport,
          unitTitle: 'U1',
        ),
        PreviewRow(
          line: 3,
          word: 'action',
          wordKey: 'action',
          definition: 'n.行为',
          definitionSource: DefinitionSource.userImport,
          unitTitle: 'U1',
        ),
      ],
      issues: const [],
      stats: const ImportStats(
        totalRows: 3,
        importableRows: 3,
        userDefinitions: 3,
        missingDefinitions: 0,
        duplicateInBatch: 0,
        duplicateInBook: 0,
        errorRows: 0,
        skippedEmptyRows: 0,
        unitCount: 1,
      ),
      fileName: 'u1.pdf',
      headerSkipped: false,
      declaredCount: 205,
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          home: ImportPreviewPage(
            args: ImportPreviewArgs(
              preview: preview,
              bookId: 'book_1',
              bookName: '我的词书',
              existingWords: 0,
            ),
          ),
        ),
      ),
    );

    expect(find.textContaining('识别 3 词，页眉标注 205 词'), findsOneWidget);
    expect(find.textContaining('来自 PDF 文本层'), findsOneWidget);
  });
}
