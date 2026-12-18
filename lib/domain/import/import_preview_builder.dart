import '../../core/text/word_normalizer.dart';
import '../entities/word_definition.dart';
import 'import_models.dart';

/// 纯函数：把「语法解析结果」变成「可编辑预览」。
/// 不查库、不查本地词库、不读时钟，便于用固定样例做回归测试。
class ImportPreviewBuilder {
  const ImportPreviewBuilder();

  ImportPreview build({
    required ParsedTable table,
    required ImportMode mode,
    required TextEncodingKind encoding,
    String? fileName,
    Set<String> existingWordKeys = const {},
    bool checkInBook = false,
  }) {
    final issues = <RowIssue>[...table.issues];
    final rows = <PreviewRow>[];
    final firstSeenAt = <String, int>{};

    for (final raw in table.rows) {
      final rowIssues = <RowIssue>[];
      final rawWord = raw.cells.isNotEmpty ? raw.cells[0] : '';
      final rawDefinition = raw.cells.length > 1 ? raw.cells[1] : null;

      final word = normalizeWordDisplay(rawWord);
      final wordKey = normalizeWordKey(rawWord);
      final definition = (rawDefinition == null || rawDefinition.trim().isEmpty)
          ? null
          : normalizeDefinitionDisplay(rawDefinition);

      if (word.isEmpty) {
        rowIssues.add(RowIssue(
          line: raw.line,
          code: ImportIssueCode.emptyWord,
          message: '单词列为空，已跳过。',
          raw: raw.raw,
        ));
      } else if (!isPlausibleWord(word)) {
        rowIssues.add(RowIssue(
          line: raw.line,
          code: ImportIssueCode.invalidWord,
          message: '单词格式不合法（需要包含英文字母，且不超过 64 字符）。',
          raw: raw.raw,
        ));
      } else if (table.delimiter == ImportDelimiter.none &&
          raw.cells.length < 2 &&
          definition == null &&
          _looksLikeWordAndDefinitionInOneCell(word)) {
        rowIssues.add(RowIssue(
          line: raw.line,
          code: ImportIssueCode.suspiciousNoDelimiter,
          message: '该行没有分隔符，但看起来是「单词 + 释义」。'
              '请改用 Tab 或竖线分隔，或在预览页拆分。',
          severity: IssueSeverity.warning,
          raw: raw.raw,
        ));
      }

      var duplicateInBatch = false;
      final firstLine = firstSeenAt[wordKey];
      if (wordKey.isNotEmpty && firstLine != null) {
        duplicateInBatch = true;
        rowIssues.add(RowIssue(
          line: raw.line,
          code: ImportIssueCode.duplicateInBatch,
          message: '与第 $firstLine 行单词重复；本次导入内部重复默认保留，可点【自动去重】合并。',
          severity: IssueSeverity.warning,
          raw: raw.raw,
        ));
      } else if (wordKey.isNotEmpty) {
        firstSeenAt[wordKey] = raw.line;
      }

      final duplicateInBook = checkInBook && existingWordKeys.contains(wordKey);
      if (duplicateInBook) {
        rowIssues.add(RowIssue(
          line: raw.line,
          code: ImportIssueCode.duplicateInBook,
          message: '词书中已存在该单词，默认跳过；可在预览页选择仍然导入。',
          severity: IssueSeverity.warning,
          raw: raw.raw,
        ));
      }

      rows.add(PreviewRow(
        line: raw.line,
        word: word,
        wordKey: wordKey,
        definition: definition,
        definitionSource: definition == null ? null : DefinitionSource.userImport,
        issues: rowIssues,
        duplicateInBatch: duplicateInBatch,
        duplicateInBook: duplicateInBook,
        // 本次导入内部重复默认保留（AC-612），只有与词书已有词重复才默认跳过。
        selected: !duplicateInBook,
        unitIndex: raw.unitIndex,
        unitTitle: raw.unitTitle,
        sectionIndex: raw.sectionIndex,
        sectionTitle: raw.sectionTitle,
      ));
      issues.addAll(rowIssues);
    }

    issues.sort((a, b) => a.line.compareTo(b.line));

    return ImportPreview(
      mode: mode,
      encoding: encoding,
      delimiter: table.delimiter,
      rows: rows,
      issues: issues,
      stats: computeImportStats(rows, totalRows: table.rows.length, skippedEmptyRows: table.skippedEmptyRows),
      fileName: fileName,
      headerSkipped: table.headerSkipped,
      ignoredLongSeparators: table.ignoredLongSeparators,
      declaredCount: table.declaredCount,
    );
  }

  /// 无分隔符时的一个保守启发式：短语（take off）不告警，
  /// 含中文或释义标点（v. / n. / ；）才提示。
  static bool _looksLikeWordAndDefinitionInOneCell(String word) {
    if (!word.contains(' ')) return false;
    final hasCjk = word.runes.any((r) => r >= 0x4E00 && r <= 0x9FFF);
    final hasDefPunctuation = RegExp(r'[.;；，]').hasMatch(word);
    return hasCjk || hasDefPunctuation;
  }
}

ImportStats computeImportStats(
  List<PreviewRow> rows, {
  required int totalRows,
  required int skippedEmptyRows,
}) {
  var importable = 0;
  var userDefinitions = 0;
  var missing = 0;
  var duplicateBatch = 0;
  var duplicateBook = 0;
  var errors = 0;
  final units = <int>{};
  // 小节按 (单元, 小节) 组合计数；单元内未显式分节的默认组合不算一个小节
  final sections = <String>{};
  for (final row in rows) {
    units.add(row.unitIndex);
    if (row.sectionIndex != 0 || row.sectionTitle != null) {
      sections.add('${row.unitIndex}/${row.sectionIndex}');
    }
    if (row.hasError) errors++;
    if (!row.importable) continue;
    importable++;
    if (row.missingDefinition) {
      missing++;
    } else {
      userDefinitions++;
    }
    if (row.duplicateInBatch) duplicateBatch++;
    if (row.duplicateInBook) duplicateBook++;
  }
  return ImportStats(
    totalRows: totalRows,
    importableRows: importable,
    userDefinitions: userDefinitions,
    missingDefinitions: missing,
    duplicateInBatch: duplicateBatch,
    duplicateInBook: duplicateBook,
    errorRows: errors,
    skippedEmptyRows: skippedEmptyRows,
    unitCount: units.isEmpty ? 0 : units.length,
    sectionCount: sections.isEmpty ? 0 : sections.length,
  );
}
