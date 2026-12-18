import 'dart:isolate';
import 'dart:typed_data';

import '../../core/text/word_normalizer.dart';
import '../../domain/entities/word_definition.dart';
import '../../domain/import/import_models.dart';
import '../../domain/import/import_ports.dart';
import '../../domain/import/import_preview_builder.dart';
import 'encoding_detector.dart';
import 'excel_workbook_reader.dart';
import 'pdf_word_table_parser.dart';
import 'text_table_parser.dart';

/// 导入管线：解码 → 解析 → 书内查重 → 补本地词库释义 → 预览。
///
/// 三路入口（粘贴 / TXT / Excel）共用同一个预览构建器：
///   * 粘贴、TXT、CSV 走编码探测 + 文本表格解析；
///   * Excel（xls/xlsx）按魔数识别，扩展名不作为唯一依据（用户改名很常见）。
class ImportPipeline {
  ImportPipeline({
    required this.dictionary,
    required this.bookIndex,
    this.detector = const EncodingDetector(),
    this.parser = const TextTableParser(),
    this.builder = const ImportPreviewBuilder(),
    this.excelReader = const ExcelWorkbookReader(),
    this.isolateThresholdBytes = 256 * 1024,
    this.pdfiumModulePath,
  });

  final LocalDictionaryPort dictionary;
  final BookWordIndexPort bookIndex;
  final EncodingDetector detector;
  final TextTableParser parser;
  final ImportPreviewBuilder builder;
  final ExcelWorkbookReader excelReader;
  final int isolateThresholdBytes;

  /// 仅桌面测试用：显式指定 PDFium 动态库；真机走插件自带原生库。
  final String? pdfiumModulePath;

  /// 硬上限：超过直接拒绝，绝不静默截断（03 文档第 8 节）。
  static const int maxTextBytes = 32 * 1024 * 1024;
  static const int maxRows = 200000;

  Future<ImportPreview> prepare(ImportRequest request, {String? wordBookId}) async {
    final parsed = await _parse(request);
    final table = parsed.table;

    var existing = const <String>{};
    if (wordBookId != null && table.rows.isNotEmpty) {
      final keys = table.rows
          .map((row) => normalizeWordKey(row.cells.isEmpty ? '' : row.cells.first))
          .where((key) => key.isNotEmpty)
          .toSet();
      if (keys.isNotEmpty) {
        existing = await bookIndex.existingWordKeys(wordBookId: wordBookId, wordKeys: keys);
      }
    }

    var preview = builder.build(
      table: table,
      mode: request.mode,
      encoding: parsed.encoding,
      fileName: request.fileName,
      existingWordKeys: existing,
      checkInBook: wordBookId != null,
    );

    if (preview.rows.isEmpty) {
      preview = preview.copyWith(issues: [
        ...preview.issues,
        RowIssue(
          line: 1,
          code: ImportIssueCode.noRows,
          message: switch (parsed.encoding) {
            TextEncodingKind.unknown =>
              'Excel 里没有解析到可导入的行。请确认第一张工作表的 A 列是单词、B 列是释义。',
            TextEncodingKind.pdf =>
              'PDF 里没有解析到可导入的行。请确认是文字版「序号｜单词｜释义」表格。',
            _ => '没有解析到可导入的行。请检查分隔符（Tab / 竖线）与文件编码。',
          },
        ),
      ]);
    }

    return _fillMissingDefinitions(preview);
  }

  Future<_ParsedImport> _parse(ImportRequest request) async {
    // PDF 一律在后台 isolate 里用 PDFium 取文本层，主线程不碰解析。
    if (request.mode == ImportMode.pdf) return _parsePdf(request);
    final size = request.bytes?.length ?? request.pastedText?.length ?? 0;
    if (request.pastedText != null || size <= isolateThresholdBytes) {
      return _parseSync(request);
    }
    return Isolate.run(() => _parseSync(request));
  }

  Future<_ParsedImport> _parsePdf(ImportRequest request) async {
    final path = request.filePath;
    if (path == null || path.isEmpty) {
      throw const ImportDecodeException(
        code: ImportIssueCode.corruptFile,
        message: '没有拿到 PDF 文件路径，请重新选择文件。',
      );
    }
    final result = await PdfWordTableParser.parseInIsolate(
      path,
      cacheDirectory: request.cacheDirectory,
      pdfiumModulePath: pdfiumModulePath,
    );
    final error = result.error;
    if (error != null) {
      throw ImportDecodeException(
        code: codeForPdfError(error),
        message: result.errorMessage ?? 'PDF 解析失败。',
      );
    }

    final issues = <RowIssue>[
      for (final warning in result.warnings)
        if (!warning.startsWith('页眉声明'))
          RowIssue(
            line: 1,
            code: ImportIssueCode.pdfParseWarning,
            message: warning,
            severity: IssueSeverity.warning,
          ),
    ];
    final rows = <RawTableRow>[];
    for (var i = 0; i < result.entries.length; i++) {
      final entry = result.entries[i];
      rows.add(
        RawTableRow(
          // 预览里的「行」用 PDF 序号，便于对照纸质书。
          line: entry.index ?? i + 1,
          cells: [entry.word, entry.definition],
          raw: '${entry.word}|${entry.definition}',
          unitIndex: entry.unitIndex,
          unitTitle: entry.unitTitle,
          sectionIndex: entry.sectionIndex,
          sectionTitle: entry.sectionTitle,
        ),
      );
    }
    return _ParsedImport(
      encoding: TextEncodingKind.pdf,
      table: ParsedTable(
        delimiter: ImportDelimiter.none,
        rows: rows,
        issues: issues,
        skippedEmptyRows: 0,
        headerSkipped: false,
        declaredCount: result.stats.declaredCount,
      ),
    );
  }

  /// PDF 解析错误 → 导入错误码（独立函数便于单测覆盖全部分支）。
  static ImportIssueCode codeForPdfError(PdfImportError error) => switch (error) {
    PdfImportError.encrypted => ImportIssueCode.encryptedFile,
    PdfImportError.pageLimit ||
    PdfImportError.sizeLimit => ImportIssueCode.limitExceeded,
    PdfImportError.noTextLayer => ImportIssueCode.pdfNoTextLayer,
    PdfImportError.emptyRows => ImportIssueCode.noRows,
    PdfImportError.corrupt => ImportIssueCode.corruptFile,
  };

  Future<ImportPreview> _fillMissingDefinitions(ImportPreview preview) async {
    final missingKeys = preview.rows
        .where((row) => row.importable && row.missingDefinition)
        .map((row) => row.wordKey)
        .where((key) => key.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (missingKeys.isEmpty) return preview;

    final found = await dictionary.lookup(missingKeys);
    if (found.isEmpty) return preview;

    final rows = preview.rows.map((row) {
      final definition = found[row.wordKey];
      if (definition == null || !row.missingDefinition) return row;
      return row.copyWith(
        definition: definition,
        definitionSource: DefinitionSource.localDict,
      );
    }).toList(growable: false);

    return preview.copyWith(
      rows: rows,
      stats: computeImportStats(
        rows,
        totalRows: preview.stats.totalRows,
        skippedEmptyRows: preview.stats.skippedEmptyRows,
      ),
    );
  }
}

class _ParsedImport {
  const _ParsedImport({required this.encoding, required this.table});

  final TextEncodingKind encoding;
  final ParsedTable table;
}

/// isolate 入口必须是顶层函数；参数与返回值都只含可发送的值类型。
_ParsedImport _parseSync(ImportRequest request) {
  const detector = EncodingDetector();
  const parser = TextTableParser();
  const excelReader = ExcelWorkbookReader();

  if (request.pastedText != null) {
    final text = request.pastedText!;
    if (text.trim().isEmpty) {
      throw const ImportDecodeException(
        code: ImportIssueCode.emptyFile,
        message: '粘贴内容为空。',
      );
    }
    _guardTextLines(text);
    final table = parser.parse(text, forcedDelimiter: request.forcedDelimiter);
    return _ParsedImport(encoding: TextEncodingKind.utf8, table: table);
  }

  final bytes = request.bytes;
  if (bytes == null || bytes.isEmpty) {
    throw const ImportDecodeException(
      code: ImportIssueCode.emptyFile,
      message: '没有收到文件内容。',
    );
  }

  // 魔数优先：把 .xls 改名成 .xlsx（或反过来）也能正确识别。
  if (looksLikeExcel(bytes)) {
    return _ParsedImport(encoding: TextEncodingKind.unknown, table: excelReader.read(bytes));
  }

  if (bytes.length > ImportPipeline.maxTextBytes) {
    throw const ImportDecodeException(
      code: ImportIssueCode.limitExceeded,
      message: '文本文件超过 32MB。请拆分后分批导入。',
    );
  }

  final decoded = detector.decode(bytes, forced: request.forcedEncoding);
  _guardTextLines(decoded.text);
  final table = parser.parse(decoded.text, forcedDelimiter: request.forcedDelimiter);
  return _ParsedImport(encoding: decoded.encoding, table: table);
}

/// 20 万行硬上限：按物理行计数，超了明确报错，不截断。
void _guardTextLines(String text) {
  var lines = 1;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit == 0x0A) {
      lines++;
    } else if (unit == 0x0D) {
      // CRLF 只算一次；单独的 CR 也算换行
      if (i + 1 >= text.length || text.codeUnitAt(i + 1) != 0x0A) lines++;
    }
  }
  if (lines > ImportPipeline.maxRows) {
    throw ImportDecodeException(
      code: ImportIssueCode.limitExceeded,
      message: '文件有 $lines 行，超过 ${ImportPipeline.maxRows} 行上限。请拆分后分批导入。',
    );
  }
}

/// xlsx（ZIP）与 xls（OLE2 复合文档）的魔数判断。
bool looksLikeExcel(Uint8List bytes) {
  if (bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04) {
    return true;
  }
  if (bytes.length >= 8) {
    const ole2 = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
    for (var i = 0; i < ole2.length; i++) {
      if (bytes[i] != ole2[i]) return false;
    }
    return true;
  }
  return false;
}
