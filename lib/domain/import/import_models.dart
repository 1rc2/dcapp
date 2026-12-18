import 'dart:typed_data';

import '../entities/word_definition.dart';

/// 导入入口。Excel 的 .xlsx / .xls 在读取层合并为一个入口，靠魔数区分。
enum ImportMode {
  paste('paste'),
  txt('txt'),
  xlsx('xlsx'),
  xls('xls'),
  csv('csv'),
  pdf('pdf');

  const ImportMode(this.code);
  final String code;
}

enum ImportDelimiter {
  tab('tab', '\t'),
  pipe('pipe', '|'),
  comma('comma', ','),
  none('none', ''),
  mixed('mixed', '');

  const ImportDelimiter(this.code, this.char);
  final String code;
  final String char;
}

enum TextEncodingKind {
  utf8('utf-8'),
  utf8Bom('utf-8-bom'),
  utf16Le('utf-16le'),
  utf16Be('utf-16be'),
  gbk('gbk'),
  pdf('pdf'),
  unknown('unknown');

  const TextEncodingKind(this.label);
  final String label;
}

enum IssueSeverity { error, warning, info }

enum ImportIssueCode {
  emptyFile('EMPTY_FILE'),
  undecodable('UNDECODABLE'),
  emptyWord('EMPTY_WORD'),
  invalidWord('INVALID_WORD'),
  wordTooLong('WORD_TOO_LONG'),
  rowTooLong('ROW_TOO_LONG'),
  suspiciousNoDelimiter('SUSPICIOUS_NO_DELIMITER'),
  tooManyColumns('TOO_MANY_COLUMNS'),
  duplicateInBatch('DUPLICATE_IN_BATCH'),
  duplicateInBook('DUPLICATE_IN_BOOK'),
  missingDefinition('MISSING_DEFINITION'),
  headerSkipped('HEADER_SKIPPED'),
  commentSkipped('COMMENT_SKIPPED'),
  noRows('NO_ROWS'),
  limitExceeded('LIMIT_EXCEEDED'),
  encryptedFile('ENCRYPTED_FILE'),
  corruptFile('CORRUPT_FILE'),
  pdfNoTextLayer('PDF_NO_TEXT_LAYER'),
  pdfParseWarning('PDF_PARSE_WARNING'),
  cellError('CELL_ERROR');

  const ImportIssueCode(this.code);
  final String code;
}

class RowIssue {
  const RowIssue({
    required this.line,
    required this.code,
    required this.message,
    this.severity = IssueSeverity.error,
    this.raw = '',
  });

  /// 1-based 行号：文本文件为物理行号；Excel 为工作表行号（含表头）。
  final int line;
  final ImportIssueCode code;
  final String message;
  final IssueSeverity severity;
  final String raw;

  Map<String, Object?> toJson() => {
    'line': line,
    'code': code.code,
    'message': message,
    'severity': severity.name,
    'raw': raw.length > 200 ? raw.substring(0, 200) : raw,
  };

  @override
  String toString() => '第 $line 行 [${code.code}] $message';
}

/// 解析后的原始行，不做业务校验。
class RawTableRow {
  const RawTableRow({
    required this.line,
    required this.cells,
    required this.raw,
    this.unitIndex = 0,
    this.unitTitle,
    this.sectionIndex = 0,
    this.sectionTitle,
  });

  final int line;
  final List<String> cells;
  final String raw;

  /// 0.8：所属单元 / 小节，只影响分组展示，不参与出词顺序（顺序仍看 position）。
  final int unitIndex;
  final String? unitTitle;
  final int sectionIndex;
  final String? sectionTitle;
}

/// 语法解析结果（不含业务校验），由 data 层的文本/Excel 解析器产出。
class ParsedTable {
  const ParsedTable({
    required this.delimiter,
    required this.rows,
    required this.issues,
    required this.skippedEmptyRows,
    required this.headerSkipped,
    this.ignoredLongSeparators = 0,
    this.declaredCount,
  });

  final ImportDelimiter delimiter;
  final List<RawTableRow> rows;
  final List<RowIssue> issues;
  final int skippedEmptyRows;
  final bool headerSkipped;

  /// 命中「每词后都跟长线」防误判时被忽略的长分隔线数量，>0 时预览页要提示。
  final int ignoredLongSeparators;

  /// PDF 页眉声明的「共 N 词」；与解析条数不一致时预览页提示。
  final int? declaredCount;
}

class DecodedText {
  const DecodedText({
    required this.text,
    required this.encoding,
    this.suspiciousLatin1 = false,
  });

  final String text;
  final TextEncodingKind encoding;

  /// UTF-8 合法但几乎全是 Latin-1 补充字符，常见于 GBK 被误判。
  final bool suspiciousLatin1;
}

class ImportRequest {
  const ImportRequest({
    required this.mode,
    this.bytes,
    this.pastedText,
    this.fileName,
    this.forcedEncoding,
    this.forcedDelimiter,
    this.filePath,
    this.cacheDirectory,
  });

  final ImportMode mode;
  final Uint8List? bytes;
  final String? pastedText;
  final String? fileName;
  final TextEncodingKind? forcedEncoding;
  final ImportDelimiter? forcedDelimiter;

  /// PDF 走文件路径解析（在后台 isolate 里打开，不复制整份文件）。
  final String? filePath;

  /// PDFium 在 isolate 里初始化用的可写目录（通常是应用缓存目录）。
  final String? cacheDirectory;
}

/// 预览里的一条补充释义（去重合并时保留，写入时与主释义一同落库）。
class PreviewDefinition {
  const PreviewDefinition({required this.text, required this.source});

  final String text;
  final DefinitionSource source;
}

/// 预览行：用户在预览页可以改释义、删行、选择保留重复。
class PreviewRow {
  const PreviewRow({
    required this.line,
    required this.word,
    required this.wordKey,
    this.definition,
    this.definitionSource,
    this.supplements = const [],
    this.issues = const [],
    this.duplicateInBatch = false,
    this.duplicateInBook = false,
    this.selected = true,
    this.unitIndex = 0,
    this.unitTitle,
    this.sectionIndex = 0,
    this.sectionTitle,
  });

  final int line;
  final String word;
  final String wordKey;
  final String? definition;

  /// 用户导入的释义为 userImport（加粗）；本地词库补全为 localDict。
  final DefinitionSource? definitionSource;

  /// 主释义之外的补充释义（自动去重合并时产生）。
  final List<PreviewDefinition> supplements;

  final List<RowIssue> issues;
  final bool duplicateInBatch;
  final bool duplicateInBook;
  final bool selected;

  /// 0.8：导入时的单元 / 小节归属（只用于分组展示）。
  final int unitIndex;
  final String? unitTitle;
  final int sectionIndex;
  final String? sectionTitle;

  bool get hasError => issues.any((i) => i.severity == IssueSeverity.error);
  bool get missingDefinition =>
      definition == null || definition!.trim().isEmpty;
  bool get importable => !hasError;

  PreviewRow copyWith({
    String? word,
    String? wordKey,
    String? definition,
    DefinitionSource? definitionSource,
    List<PreviewDefinition>? supplements,
    List<RowIssue>? issues,
    bool? duplicateInBatch,
    bool? duplicateInBook,
    bool? selected,
  }) {
    return PreviewRow(
      line: line,
      word: word ?? this.word,
      wordKey: wordKey ?? this.wordKey,
      definition: definition ?? this.definition,
      definitionSource: definitionSource ?? this.definitionSource,
      supplements: supplements ?? this.supplements,
      issues: issues ?? this.issues,
      duplicateInBatch: duplicateInBatch ?? this.duplicateInBatch,
      duplicateInBook: duplicateInBook ?? this.duplicateInBook,
      selected: selected ?? this.selected,
      unitIndex: unitIndex,
      unitTitle: unitTitle,
      sectionIndex: sectionIndex,
      sectionTitle: sectionTitle,
    );
  }
}

class ImportStats {
  const ImportStats({
    required this.totalRows,
    required this.importableRows,
    required this.userDefinitions,
    required this.missingDefinitions,
    required this.duplicateInBatch,
    required this.duplicateInBook,
    required this.errorRows,
    required this.skippedEmptyRows,
    this.unitCount = 0,
    this.sectionCount = 0,
  });

  final int totalRows;
  final int importableRows;
  final int userDefinitions;
  final int missingDefinitions;
  final int duplicateInBatch;
  final int duplicateInBook;
  final int errorRows;
  final int skippedEmptyRows;

  /// 识别到的单元 / 小节数（按行里实际出现的分组计）。
  final int unitCount;
  final int sectionCount;

  Map<String, Object?> toJson() => {
    'totalRows': totalRows,
    'importableRows': importableRows,
    'userDefinitions': userDefinitions,
    'missingDefinitions': missingDefinitions,
    'duplicateInBatch': duplicateInBatch,
    'duplicateInBook': duplicateInBook,
    'errorRows': errorRows,
    'skippedEmptyRows': skippedEmptyRows,
    'unitCount': unitCount,
    'sectionCount': sectionCount,
  };
}

class ImportPreview {
  const ImportPreview({
    required this.mode,
    required this.encoding,
    required this.delimiter,
    required this.rows,
    required this.issues,
    required this.stats,
    required this.fileName,
    required this.headerSkipped,
    this.ignoredLongSeparators = 0,
    this.declaredCount,
  });

  final ImportMode mode;
  final TextEncodingKind encoding;
  final ImportDelimiter delimiter;
  final List<PreviewRow> rows;

  /// 文件级 + 行级问题，按行号排序；UI 用它渲染错误清单。
  final List<RowIssue> issues;
  final ImportStats stats;
  final String? fileName;
  final bool headerSkipped;

  /// PDF 页眉声明的词数；解析条数对不上时预览页顶部黄条提示。
  final int? declaredCount;

  /// 长线被按「词条分隔」忽略的数量；>0 时预览页明确提示。
  final int ignoredLongSeparators;

  List<PreviewRow> get importableRows =>
      rows.where((r) => r.selected && r.importable).toList(growable: false);

  ImportPreview copyWith({
    List<PreviewRow>? rows,
    List<RowIssue>? issues,
    ImportStats? stats,
    TextEncodingKind? encoding,
    ImportDelimiter? delimiter,
  }) {
    return ImportPreview(
      mode: mode,
      encoding: encoding ?? this.encoding,
      delimiter: delimiter ?? this.delimiter,
      rows: rows ?? this.rows,
      issues: issues ?? this.issues,
      stats: stats ?? this.stats,
      fileName: fileName,
      headerSkipped: headerSkipped,
      ignoredLongSeparators: ignoredLongSeparators,
      declaredCount: declaredCount,
    );
  }
}

class ImportCommitResult {
  const ImportCommitResult({
    required this.sessionId,
    required this.insertedItems,
    required this.insertedDefinitions,
    required this.skippedRows,
    required this.elapsed,
  });

  final String sessionId;
  final int insertedItems;
  final int insertedDefinitions;
  final int skippedRows;
  final Duration elapsed;
}

/// 解码失败（编码无法识别、空文件）单独用异常抛出：
/// 这时连一行都解析不出来，没有「预览」可言。
class ImportDecodeException implements Exception {
  const ImportDecodeException({
    required this.code,
    required this.message,
    this.line,
  });

  final ImportIssueCode code;
  final String message;
  final int? line;

  @override
  String toString() => 'ImportDecodeException($code, line=$line): $message';
}
