import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:wordbook/data/import/import_pipeline.dart';
import 'package:wordbook/data/import/pdf_word_table_parser.dart';
import 'package:wordbook/domain/import/import_models.dart';

/// 真值：与 0.9.0 内置词书同一份词表（md5 654446e7d6a1634a78be8465a17b46ce）。
List<(String, String, int, String?)> _truth() {
  final rows = <(String, String, int, String?)>[];
  var unitIndex = -1;
  String? section;
  for (final line in File('test/fixtures/liuxiaoyan_u1-u18.txt').readAsLinesSync()) {
    final text = line.trim();
    if (text.isEmpty) continue;
    if (text.startsWith('##')) {
      section = text.substring(2).trim();
      continue;
    }
    if (text.startsWith('#')) {
      unitIndex++;
      section = null;
      continue;
    }
    final parts = text.split('|');
    rows.add((
      parts[0].trim(),
      parts.length > 1 ? parts[1].trim() : '',
      unitIndex,
      section,
    ));
  }
  return rows;
}

/// 回放真实 PDF 的文本块（由 PDFium 抽取，见 fixtures 说明）。
List<PdfWordEntry> _layout(String name) {
  final json =
      jsonDecode(File('test/fixtures/pdf/${name}_fragments.json').readAsStringSync())
          as Map<String, Object?>;
  final entries = <PdfWordEntry>[];
  for (final raw in (json['pages'] as List).cast<Map<String, Object?>>()) {
    final blocks = [
      for (final block in (raw['fragments'] as List).cast<Map<String, Object?>>())
        PdfTextBlock(
          text: block['t'] as String,
          left: (block['l'] as num).toDouble(),
          top: (block['top'] as num).toDouble(),
          right: (block['r'] as num).toDouble(),
          bottom: (block['b'] as num).toDouble(),
        ),
    ];
    entries.addAll(
      PdfWordTableParser.layoutPageBlocks(
        blocks: blocks,
        pageWidth: (raw['width'] as num).toDouble(),
        pageNo: (raw['page'] as num).toInt(),
      ),
    );
  }
  return entries;
}

void _expectNoSplit(List<PdfWordEntry> entries, List<(String, String, String?)> truth) {
  expect(entries, hasLength(truth.length));
  for (var i = 0; i < truth.length; i++) {
    expect(entries[i].word, truth[i].$1, reason: '第 ${i + 1} 条单词串行');
    // 释义逐字一致 = 没有把上一/下一行的释义串到这个词上
    expect(entries[i].definition, truth[i].$2, reason: '${truth[i].$1} 的释义被串行');
    expect(entries[i].index, i + 1);
  }
}

void main() {
  test('样本 U1：201 条，顺序与释义逐字一致、0 串行', () {
    final entries = _layout('u1');
    final u1 = _truth()
        .where((row) => row.$3 == 0)
        .map((row) => (row.$1, row.$2, row.$4))
        .toList();
    expect(u1, hasLength(201));
    _expectNoSplit(entries, u1);
    expect(entries.first.word, 'ambition');
    expect(entries.last.word, 'swallow');
    expect(entries.map((e) => e.page).toSet(), {1, 2, 3, 4, 5});
  });

  test('样本 U18：409 条（aa~dd、ee~hh、ii~ll、mm~pp），0 串行', () {
    final entries = _layout('u18');
    final truth = _truth()
        .where(
          (row) => const {'aa~dd', 'ee~hh', 'ii~ll', 'mm~pp'}.contains(row.$4),
        )
        .map((row) => (row.$1, row.$2, row.$4))
        .toList();
    expect(truth, hasLength(409));
    _expectNoSplit(entries, truth);
    expect(entries.first.word, 'abdomen');
    expect(entries.last.word, 'pyramid');
    expect(entries.map((e) => e.page).toSet().length, 9);
  });

  test('序号连续且不重复：两份样本都从 1 开始到末条', () {
    for (final name in const ['u1', 'u18']) {
      final entries = _layout(name);
      expect(
        entries.map((entry) => entry.index).toList(),
        List.generate(entries.length, (i) => i + 1),
        reason: '$name 的序号不连续',
      );
      expect(entries.every((entry) => entry.definition.isNotEmpty), isTrue);
    }
  });

  test('单元来自页眉：U1 / U18', () {
    expect(PdfWordTableParser.unitFromTitle('U1 L1、L2、L3、L4全部单词图书顺序'), 'U1');
    expect(PdfWordTableParser.unitFromTitle('U18 aa~dd、ee~hh、ii~ll、mm~pp全部单词图书顺序'), 'U18');
    expect(PdfWordTableParser.unitFromTitle('四级核心'), isNull);
  });

  test('超过 30MB 直接拒绝，不进解析', () async {
    final dir = await Directory.systemTemp.createTemp('pdf_limit_');
    final file = File('${dir.path}/big.pdf');
    final handle = await file.open(mode: FileMode.write);
    await handle.truncate(PdfWordTableParser.maxBytes + 1);
    await handle.close();
    final result = await const PdfWordTableParser().parseFile(file.path);
    expect(result.error, PdfImportError.sizeLimit);
    expect(result.entries, isEmpty);
    await dir.delete(recursive: true);
  });

  test('端到端（PDFium）：样本 PDF 201 / 409 条，单元取页眉', () async {
    final pdfium = _pdfiumPath();
    if (pdfium == null) {
      markTestSkipped('本机没有 PDFium 动态库（设置 PDFIUM_PATH 后可跑真机同款解析）');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('pdf_e2e_');
    final u1 = await const PdfWordTableParser().parseFile(
      'test/fixtures/pdf/u1.pdf',
      cacheDirectory: dir.path,
      pdfiumModulePath: pdfium,
    );
    expect(u1.error, isNull);
    expect(u1.stats.rows, 201);
    expect(u1.stats.declaredCount, 201);
    expect(u1.stats.seqGaps, 0);
    expect(u1.stats.seqDuplicates, 0);
    expect(u1.stats.rowsWithoutDefinition, 0);
    expect(u1.stats.pages, 5);
    expect(u1.entries.map((e) => e.unitTitle).toSet(), {'U1'});
    expect(u1.entries.first.word, 'ambition');
    expect(u1.entries.last.word, 'swallow');

    final u18 = await const PdfWordTableParser().parseFile(
      'test/fixtures/pdf/u18.pdf',
      cacheDirectory: dir.path,
      pdfiumModulePath: pdfium,
    );
    expect(u18.error, isNull);
    expect(u18.stats.rows, 409);
    expect(u18.stats.declaredCount, 409);
    expect(u18.stats.seqGaps, 0);
    expect(u18.stats.seqDuplicates, 0);
    expect(u18.entries.map((e) => e.unitTitle).toSet(), {'U18'});
    // 表内没有小节标题行时不硬凑小节
    expect(u18.entries.every((e) => e.sectionIndex == 0), isTrue);
    await dir.delete(recursive: true);
  });

  test('端到端（PDFium）：损坏文件、无文本层、页数超限都有明确错误', () async {
    final pdfium = _pdfiumPath();
    if (pdfium == null) {
      markTestSkipped('本机没有 PDFium 动态库');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('pdf_bad_');
    final parser = const PdfWordTableParser();

    final corrupt = File('${dir.path}/broken.pdf');
    await corrupt.writeAsBytes(List<int>.generate(2048, (i) => (i * 37) % 256));
    final corruptResult = await parser.parseFile(
      corrupt.path,
      cacheDirectory: dir.path,
      pdfiumModulePath: pdfium,
    );
    expect(corruptResult.error, PdfImportError.corrupt);

    final blank = File('${dir.path}/blank.pdf');
    await blank.writeAsBytes(await _blankPdfBytes());
    final blankResult = await parser.parseFile(
      blank.path,
      cacheDirectory: dir.path,
      pdfiumModulePath: pdfium,
    );
    expect(blankResult.error, PdfImportError.noTextLayer);

    final many = File('${dir.path}/many.pdf');
    await many.writeAsBytes(await _manyPagesPdfBytes(PdfWordTableParser.maxPages + 1));
    final manyResult = await parser.parseFile(
      many.path,
      cacheDirectory: dir.path,
      pdfiumModulePath: pdfium,
    );
    expect(manyResult.error, PdfImportError.pageLimit);
    expect(manyResult.errorMessage, contains('${PdfWordTableParser.maxPages + 1} 页'));

    await dir.delete(recursive: true);
  });

  test('PDF 错误码到导入错误码的映射完整', () {
    expect(
      ImportPipeline.codeForPdfError(PdfImportError.encrypted),
      ImportIssueCode.encryptedFile,
    );
    expect(
      ImportPipeline.codeForPdfError(PdfImportError.corrupt),
      ImportIssueCode.corruptFile,
    );
    expect(
      ImportPipeline.codeForPdfError(PdfImportError.noTextLayer),
      ImportIssueCode.pdfNoTextLayer,
    );
    expect(
      ImportPipeline.codeForPdfError(PdfImportError.emptyRows),
      ImportIssueCode.noRows,
    );
    for (final error in [PdfImportError.pageLimit, PdfImportError.sizeLimit]) {
      expect(ImportPipeline.codeForPdfError(error), ImportIssueCode.limitExceeded);
    }
  });
}

String? _pdfiumPath() {
  final fromEnv = Platform.environment['PDFIUM_PATH'];
  if (fromEnv != null && File(fromEnv).existsSync()) return fromEnv;
  // flutter test 在 Linux 上会把原生资产构建到这个目录
  for (final path in const [
    'build/native_assets/linux/libpdfium.so',
  ]) {
    if (File(path).existsSync()) return File(path).absolute.path;
  }
  return null;
}

Future<List<int>> _blankPdfBytes() async {
  final document = pw.Document();
  document.addPage(pw.Page(build: (context) => pw.SizedBox()));
  return document.save();
}

Future<List<int>> _manyPagesPdfBytes(int pages) async {
  final document = pw.Document();
  for (var i = 0; i < pages; i++) {
    document.addPage(
      pw.Page(build: (context) => pw.Center(child: pw.Text('page ${i + 1}'))),
    );
  }
  return document.save();
}
