import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart' as charset;
import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/data/import/import_pipeline.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/import/import_models.dart';
import 'package:wordbook/domain/import/import_ports.dart';

class _FakeDictionary implements LocalDictionaryPort {
  _FakeDictionary([this.entries = const {}]);

  final Map<String, String> entries;
  int lookupCalls = 0;

  @override
  Future<Map<String, String>> lookup(List<String> wordKeys) async {
    lookupCalls++;
    return {
      for (final key in wordKeys)
        if (entries.containsKey(key)) key: entries[key]!,
    };
  }
}

class _FakeBookIndex implements BookWordIndexPort {
  _FakeBookIndex(this.existing);

  final Set<String> existing;
  List<String>? lastRequested;

  @override
  Future<Set<String>> existingWordKeys({
    required String wordBookId,
    required Iterable<String> wordKeys,
  }) async {
    lastRequested = wordKeys.toList();
    return existing.intersection(wordKeys.toSet());
  }
}

void main() {
  late _FakeDictionary dictionary;
  late _FakeBookIndex bookIndex;
  late ImportPipeline pipeline;

  setUp(() {
    dictionary = _FakeDictionary({'ability': 'n. 能力', 'absent': 'adj. 缺席的'});
    bookIndex = _FakeBookIndex({'abandon'});
    pipeline = ImportPipeline(dictionary: dictionary, bookIndex: bookIndex);
  });

  test('粘贴：竖线分隔、物理行号、缺释义由本地词库补全', () async {
    final preview = await pipeline.prepare(const ImportRequest(
      mode: ImportMode.paste,
      pastedText: 'abandon|v. 放弃\n\n'
          'ability\n'
          'absorb\tv. 吸收\n',
    ));

    expect(preview.delimiter, ImportDelimiter.mixed);
    expect(preview.rows.map((r) => r.line).toList(), [1, 3, 4]);
    expect(preview.rows[0].definition, 'v. 放弃');
    expect(preview.rows[0].definitionSource, DefinitionSource.userImport);
    expect(preview.rows[1].definition, 'n. 能力');
    expect(preview.rows[1].definitionSource, DefinitionSource.localDict);
    expect(preview.stats.totalRows, 3);
    expect(preview.stats.skippedEmptyRows, 1);
    expect(preview.stats.missingDefinitions, 0);
  });

  test('TXT：UTF-8 严格解码', () async {
    final bytes = Uint8List.fromList(utf8.encode('abandon\tv. 放弃\nabsorb\tv. 吸收\n'));
    final preview = await pipeline.prepare(
      ImportRequest(mode: ImportMode.txt, bytes: bytes, fileName: 'words.txt'),
    );
    expect(preview.encoding, TextEncodingKind.utf8);
    expect(preview.rows.length, 2);
    expect(preview.fileName, 'words.txt');
  });

  test('TXT：GBK 回退解码，中文不乱码', () async {
    final bytes = Uint8List.fromList(charset.gbk.encode('abandon|v. 放弃\n'));
    final preview = await pipeline.prepare(
      ImportRequest(mode: ImportMode.txt, bytes: bytes),
    );
    expect(preview.encoding, TextEncodingKind.gbk);
    expect(preview.rows.single.definition, 'v. 放弃');
  });

  test('TXT：UTF-16LE BOM（Excel 另存 Unicode 文本）', () async {
    final text = 'abandon\tv. 放弃\r\n';
    final bytes = Uint8List.fromList([
      0xFF,
      0xFE,
      for (final unit in text.codeUnits) ...[unit & 0xFF, (unit >> 8) & 0xFF],
    ]);
    final preview = await pipeline.prepare(
      ImportRequest(mode: ImportMode.txt, bytes: bytes),
    );
    expect(preview.encoding, TextEncodingKind.utf16Le);
    expect(preview.rows.single.word, 'abandon');
  });

  test('书内已存在：默认不选中，但保留在预览里', () async {
    final preview = await pipeline.prepare(
      const ImportRequest(mode: ImportMode.paste, pastedText: 'abandon|v. 放弃\n'),
      wordBookId: 'book_a',
    );
    expect(preview.rows.single.duplicateInBook, isTrue);
    expect(preview.rows.single.selected, isFalse);
    expect(preview.stats.duplicateInBook, 1);
    expect(bookIndex.lastRequested, contains('abandon'));
  });

  test('强制分隔符覆盖自动探测', () async {
    final preview = await pipeline.prepare(const ImportRequest(
      mode: ImportMode.paste,
      pastedText: 'access|n. 通道|机会\n',
      forcedDelimiter: ImportDelimiter.pipe,
    ));
    expect(preview.rows.single.definition, 'n. 通道|机会');
  });

  test('空粘贴报 EMPTY_FILE；仅表头给 NO_ROWS 且不静默返回空', () async {
    expect(
      () => pipeline.prepare(const ImportRequest(mode: ImportMode.paste, pastedText: '  \n ')),
      throwsA(isA<ImportDecodeException>()
          .having((e) => e.code, 'code', ImportIssueCode.emptyFile)),
    );

    final preview = await pipeline.prepare(
      const ImportRequest(mode: ImportMode.paste, pastedText: '单词|释义\n'),
    );
    expect(preview.rows, isEmpty);
    expect(preview.issues.any((i) => i.code == ImportIssueCode.noRows), isTrue);
  });

  test('超过 20 万行直接拒绝，提示分批，不截断', () async {
    final text = List.filled(ImportPipeline.maxRows + 1, 'abandon').join('\n');
    expect(
      () => pipeline.prepare(ImportRequest(mode: ImportMode.paste, pastedText: text)),
      throwsA(isA<ImportDecodeException>()
          .having((e) => e.code, 'code', ImportIssueCode.limitExceeded)),
    );
  });

  test('大文件走 isolate：解析结果与主线程一致', () async {
    final buffer = StringBuffer();
    for (var i = 0; i < 15000; i++) {
      buffer.writeln('word$i|n. 释义 $i');
    }
    final bytes = Uint8List.fromList(utf8.encode(buffer.toString()));
    expect(bytes.length, greaterThan(256 * 1024));

    final preview = await pipeline.prepare(
      ImportRequest(mode: ImportMode.txt, bytes: bytes),
    );
    expect(preview.rows.length, 15000);
    expect(preview.rows.last.word, 'word14999');
  });

  test('预览统计单元 / 小节数，并把分组写进每行', () async {
    final preview = await pipeline.prepare(const ImportRequest(
      mode: ImportMode.paste,
      pastedText: '# 第一单元\n'
          'abandon|v. 放弃\n'
          'ability|n. 能力\n'
          '## 第一组\n'
          'absorb|v. 吸收\n'
          '# 第二单元\n'
          'accent|n. 口音\n'
          'access|n. 通道\n'
          '-----\n'
          'accept|v. 接受\n',
    ));

    expect(preview.stats.unitCount, 2);
    expect(preview.stats.sectionCount, 2);
    expect(preview.rows.map((row) => row.unitTitle).toList(), [
      '第一单元',
      '第一单元',
      '第一单元',
      '第二单元',
      '第二单元',
      '第二单元',
    ]);
    expect(preview.rows.map((row) => row.sectionTitle).toList(), [
      null,
      null,
      '第一组',
      null,
      null,
      null,
    ]);
    expect(preview.ignoredLongSeparators, 0);
  });

  test('每词后跟长线时提示「长线按词条分隔处理」，词数与单元数不变', () async {
    final preview = await pipeline.prepare(const ImportRequest(
      mode: ImportMode.paste,
      pastedText: 'abandon|v. 放弃\n'
          '==============\n'
          'ability|n. 能力\n'
          '==============\n'
          'absorb|v. 吸收\n',
    ));

    expect(preview.rows, hasLength(3));
    expect(preview.stats.unitCount, 1);
    expect(preview.ignoredLongSeparators, 2);
  });

  test('PDF：解析结果进同一条预览管线，带单元与页眉词数', () async {
    final pdfium = _pdfiumPath();
    if (pdfium == null) {
      markTestSkipped('本机没有 PDFium 动态库');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('pdf_pipe_');
    final pdfPipeline = ImportPipeline(
      dictionary: dictionary,
      bookIndex: bookIndex,
      pdfiumModulePath: pdfium,
    );
    final preview = await pdfPipeline.prepare(
      ImportRequest(
        mode: ImportMode.pdf,
        filePath: 'test/fixtures/pdf/u1.pdf',
        cacheDirectory: dir.path,
        fileName: 'u1.pdf',
      ),
      wordBookId: 'book_1',
    );

    expect(preview.mode, ImportMode.pdf);
    expect(preview.encoding, TextEncodingKind.pdf);
    expect(preview.rows, hasLength(201));
    expect(preview.declaredCount, 201);
    expect(preview.stats.unitCount, 1);
    expect(preview.rows.first.unitTitle, 'U1');
    expect(preview.rows.every((row) => row.definition != null), isTrue);
    expect(preview.rows.every((row) => row.importable), isTrue);
    await dir.delete(recursive: true);
  });
}

String? _pdfiumPath() {
  final fromEnv = Platform.environment['PDFIUM_PATH'];
  if (fromEnv != null && File(fromEnv).existsSync()) return fromEnv;
  const built = 'build/native_assets/linux/libpdfium.so';
  return File(built).existsSync() ? File(built).absolute.path : null;
}
