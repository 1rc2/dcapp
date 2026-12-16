import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/import/import_models.dart';
import 'package:wordbook/domain/import/import_preview_builder.dart';
import 'package:wordbook/domain/import/import_preview_editor.dart';
import 'package:wordbook/data/import/text_table_parser.dart';

void main() {
  const editor = ImportPreviewEditor();

  ImportPreview previewOf(String text) {
    final table = const TextTableParser().parse(text);
    return const ImportPreviewBuilder().build(
      table: table,
      mode: ImportMode.paste,
      encoding: TextEncodingKind.utf8,
    );
  }

  test('编辑释义：来源变 user_import，统计同步', () {
    final preview = previewOf('abandon\nability|n.能力\n');
    final edited = editor.updateDefinition(preview, 1, 'v.放弃');
    final row = edited.rows.first;
    expect(row.definitionSource, DefinitionSource.userImport);
    expect(row.missingDefinition, isFalse);
    expect(edited.rows[1].definitionSource, DefinitionSource.userImport);
    expect(edited.stats.missingDefinitions, 0);
    expect(edited.stats.userDefinitions, 2);
  });

  test('删除行：总数与统计同步减少', () {
    final preview = previewOf('abandon|v.放弃\nability|n.能力\n');
    final deleted = editor.deleteRow(preview, 1);
    expect(deleted.rows.length, 1);
    expect(deleted.rows.single.word, 'ability');
    expect(deleted.stats.totalRows, 1);
  });

  test('自动去重：用户释义主位，词库释义保留为补充', () {
    final preview = ImportPreview(
      mode: ImportMode.paste,
      encoding: TextEncodingKind.utf8,
      delimiter: ImportDelimiter.pipe,
      rows: [
        PreviewRow(
          line: 1,
          word: 'abandon',
          wordKey: 'abandon',
          definition: 'v.放弃',
          definitionSource: DefinitionSource.userImport,
          duplicateInBatch: true,
        ),
        PreviewRow(
          line: 2,
          word: 'abandon',
          wordKey: 'abandon',
          definition: 'v.抛弃；放弃',
          definitionSource: DefinitionSource.localDict,
          duplicateInBatch: true,
        ),
      ],
      issues: const [],
      stats: const ImportStats(
        totalRows: 2,
        importableRows: 2,
        userDefinitions: 1,
        missingDefinitions: 1,
        duplicateInBatch: 2,
        duplicateInBook: 0,
        errorRows: 0,
        skippedEmptyRows: 0,
      ),
      fileName: null,
      headerSkipped: false,
    );

    final merged = editor.autoDedupe(preview);
    expect(merged.rows.length, 1);
    final row = merged.rows.single;
    expect(row.definition, 'v.放弃');
    expect(row.definitionSource, DefinitionSource.userImport);
    expect(row.supplements.length, 1);
    expect(row.supplements.single.source, DefinitionSource.localDict);
    expect(row.supplements.single.text, 'v.抛弃；放弃');
  });

  test('两条用户释义不同：识别为冲突组，不静默覆盖', () {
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
          word: 'abandon',
          wordKey: 'abandon',
          definition: 'v.遗弃',
          definitionSource: DefinitionSource.userImport,
        ),
      ],
      issues: const [],
      stats: const ImportStats(
        totalRows: 2,
        importableRows: 2,
        userDefinitions: 2,
        missingDefinitions: 0,
        duplicateInBatch: 1,
        duplicateInBook: 0,
        errorRows: 0,
        skippedEmptyRows: 0,
      ),
      fileName: null,
      headerSkipped: false,
    );
    expect(editor.conflictingUserGroups(preview), 1);
    final merged = editor.autoDedupe(preview);
    expect(merged.rows.single.definition, 'v.放弃');
    expect(merged.rows.single.supplements.single.text, 'v.遗弃');
  });
}
