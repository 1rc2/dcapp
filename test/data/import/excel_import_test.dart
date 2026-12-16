import 'dart:io';
import 'dart:typed_data';

import 'package:excel_plus/excel_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/data/import/excel_workbook_reader.dart';
import 'package:wordbook/data/import/import_pipeline.dart';
import 'package:wordbook/domain/import/import_models.dart';
import 'package:wordbook/domain/import/import_ports.dart';

class _FakeDictionary implements LocalDictionaryPort {
  _FakeDictionary(this.entries);

  final Map<String, String> entries;
  List<List<String>> calls = [];

  @override
  Future<Map<String, String>> lookup(List<String> wordKeys) async {
    calls.add(wordKeys);
    return {
      for (final key in wordKeys)
        if (entries.containsKey(key)) key: entries[key]!,
    };
  }
}

class _EmptyBookIndex implements BookWordIndexPort {
  @override
  Future<Set<String>> existingWordKeys({
    required String wordBookId,
    required Iterable<String> wordKeys,
  }) async =>
      const {};
}

Uint8List buildWorkbook(List<List<CellValue?>> rows) {
  final excel = Excel.createExcel();
  final sheet = excel['Sheet1'];
  for (final row in rows) {
    sheet.appendRow(row);
  }
  final bytes = excel.encode();
  if (bytes == null) throw StateError('工作簿编码失败');
  return Uint8List.fromList(bytes);
}

void main() {
  const reader = ExcelWorkbookReader();

  test('读取第一张表：表头跳过、空行占行号、只取 A/B 列', () {
    final bytes = buildWorkbook([
      [TextCellValue('单词'), TextCellValue('释义')],
      [TextCellValue('abandon'), TextCellValue('v. 放弃')],
      [TextCellValue(''), TextCellValue('')],
      [TextCellValue('absorb'), TextCellValue('v. 吸收')],
      [TextCellValue('abandon'), TextCellValue('v. 放弃'), TextCellValue('第三列忽略')],
    ]);

    final table = reader.read(bytes);
    expect(table.headerSkipped, isTrue);
    expect(table.delimiter, ImportDelimiter.none);
    expect(table.rows.map((r) => r.line).toList(), [2, 4, 5]);
    expect(table.rows[0].cells, ['abandon', 'v. 放弃']);
    expect(table.rows[1].cells, ['absorb', 'v. 吸收']);
    expect(table.rows[2].cells.length, 2);
  });

  test('B 列为空：释义缺失，交给本地词库补全', () async {
    final bytes = buildWorkbook([
      [TextCellValue('abandon'), null],
    ]);
    final table = reader.read(bytes);
    expect(table.rows.single.cells, ['abandon', '']);

    final dictionary = _FakeDictionary({'abandon': 'v. 放弃；抛弃'});
    final pipeline = ImportPipeline(
      dictionary: dictionary,
      bookIndex: _EmptyBookIndex(),
    );
    final preview = await pipeline.prepare(
      ImportRequest(mode: ImportMode.xlsx, bytes: bytes, fileName: 'demo.xlsx'),
    );
    expect(preview.rows.single.definition, 'v. 放弃；抛弃');
    expect(preview.rows.single.definitionSource, isNotNull);
    expect(preview.stats.missingDefinitions, 0);
  });

  test('扩展名不可信：mode=txt 但字节是 xlsx，仍走 Excel 解析', () async {
    final bytes = buildWorkbook([
      [TextCellValue('abandon'), TextCellValue('v. 放弃')],
    ]);
    final pipeline = ImportPipeline(
      dictionary: _FakeDictionary(const {}),
      bookIndex: _EmptyBookIndex(),
    );
    final preview = await pipeline.prepare(
      ImportRequest(mode: ImportMode.txt, bytes: bytes, fileName: 'renamed.txt'),
    );
    expect(preview.rows.single.word, 'abandon');
    expect(preview.encoding, TextEncodingKind.unknown);
  });

  test('损坏的 xlsx 报 CORRUPT_FILE，空文件报 EMPTY_FILE', () {
    expect(
      () => reader.read(Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, 0, 0, 0])),
      throwsA(isA<ImportDecodeException>()
          .having((e) => e.code, 'code', ImportIssueCode.corruptFile)),
    );
    expect(
      () => reader.read(Uint8List(0)),
      throwsA(isA<ImportDecodeException>()
          .having((e) => e.code, 'code', ImportIssueCode.emptyFile)),
    );
  });

  test('Excel 里没有可导入行时给出 NO_ROWS，不返回空预览', () async {
    final bytes = buildWorkbook([
      [TextCellValue('单词'), TextCellValue('释义')],
    ]);
    final pipeline = ImportPipeline(
      dictionary: _FakeDictionary(const {}),
      bookIndex: _EmptyBookIndex(),
    );
    final preview = await pipeline.prepare(
      ImportRequest(mode: ImportMode.xlsx, bytes: bytes),
    );
    expect(preview.rows, isEmpty);
    expect(
      preview.issues.any((issue) => issue.code == ImportIssueCode.noRows),
      isTrue,
    );
  });

  test('真实 BIFF8 .xls（LibreOffice 生成）：中文不乱码、空行占行号', () async {
    final bytes = File('test/fixtures/words.xls').readAsBytesSync();
    expect(looksLikeExcel(bytes), isTrue);
    expect(bytes.sublist(0, 8), [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]);

    final table = reader.read(bytes);
    expect(table.headerSkipped, isTrue);
    expect(table.rows.map((row) => row.line).toList(), [2, 3, 5, 6]);
    expect(table.rows[0].cells, ['abandon', 'v. 放弃；抛弃']);
    expect(table.rows[1].cells, ['ability', 'n. 能力']);
    expect(table.rows[2].cells, ['absorb', 'v. 吸收；使全神贯注']);
    expect(table.rows[3].cells, ['abstract', '']);

    // 无 B 列释义的行走本地词库补全，而不是报错
    final dictionary = _FakeDictionary({'abstract': 'adj. 抽象的'});
    final pipeline = ImportPipeline(
      dictionary: dictionary,
      bookIndex: _EmptyBookIndex(),
    );
    final preview = await pipeline.prepare(
      ImportRequest(mode: ImportMode.xls, bytes: bytes, fileName: 'words.xls'),
    );
    expect(preview.rows.length, 4);
    expect(preview.rows.last.definition, 'adj. 抽象的');
    expect(preview.stats.userDefinitions, 4);
    expect(preview.stats.missingDefinitions, 0);
  });
}
