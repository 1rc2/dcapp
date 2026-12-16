import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/data/import/text_table_parser.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/import/import_models.dart';
import 'package:wordbook/domain/import/import_preview_builder.dart';

void main() {
  const parser = TextTableParser();
  const builder = ImportPreviewBuilder();

  ImportPreview build(String text, {Set<String> existing = const {}, bool checkInBook = false}) {
    return builder.build(
      table: parser.parse(text),
      mode: ImportMode.paste,
      encoding: TextEncodingKind.utf8,
      existingWordKeys: existing,
      checkInBook: checkInBook,
    );
  }

  test('有释义标为 user_import，缺释义留空', () {
    final preview = build('abandon|v.放弃\nability\n');
    expect(preview.rows[0].definitionSource, DefinitionSource.userImport);
    expect(preview.rows[0].missingDefinition, isFalse);
    expect(preview.rows[1].definition, isNull);
    expect(preview.rows[1].missingDefinition, isTrue);
    expect(preview.stats.userDefinitions, 1);
    expect(preview.stats.missingDefinitions, 1);
  });

  test('同批重复：默认保留并标记，提示可自动去重', () {
    final preview = build('abandon|v.放弃\nabsorb|v.吸收\nabandon|v.放弃\n');
    expect(preview.rows[2].duplicateInBatch, isTrue);
    expect(preview.rows[2].selected, isTrue);
    expect(preview.stats.duplicateInBatch, 1);
    expect(
      preview.rows[2].issues.any((i) => i.message.contains('第 1 行')),
      isTrue,
    );
  });

  test('词书内已存在：可识别且默认不选中', () {
    final preview = build('abandon|v.放弃\n', existing: {'abandon'}, checkInBook: true);
    expect(preview.rows.single.duplicateInBook, isTrue);
    expect(preview.rows.single.selected, isFalse);
    expect(preview.stats.duplicateInBook, 1);
  });

  test('空单词行是错误，不参与导入', () {
    final preview = build('|v.放弃\nabandon|v.放弃\n');
    expect(preview.rows.first.hasError, isTrue);
    expect(preview.rows.first.importable, isFalse);
    expect(preview.stats.errorRows, 1);
    expect(preview.importableRows.length, 1);
  });

  test('无分隔符但像「单词 释义」的行给告警，不拦截', () {
    final preview = build('abandon v.放弃\n');
    expect(preview.rows.single.issues.single.code, ImportIssueCode.suspiciousNoDelimiter);
    expect(preview.rows.single.importable, isTrue);
  });

  test('短语（take off）不会误报告警', () {
    final preview = build('take off\n');
    expect(preview.rows.single.issues, isEmpty);
  });

  test('全角字母与零宽字符被归一化', () {
    final preview = build('ａｂａｎｄｏｎ\u200B|v.放弃\n');
    expect(preview.rows.single.word, 'abandon');
    expect(preview.rows.single.wordKey, 'abandon');
  });

  test('表头不进入预览行', () {
    final preview = build('word\tdefinition\nabandon\tv.放弃\n');
    expect(preview.headerSkipped, isTrue);
    expect(preview.rows.length, 1);
  });
}
