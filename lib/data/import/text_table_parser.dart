import '../../domain/import/import_models.dart';

/// 纯文本表格解析：粘贴 / TXT / CSV 共用。
///
/// 与 Excel 的边界：
///   * 文本行号 = 物理行号（从 1 开始，空行也占行号）
///   * 分隔符支持 Tab / `|` / `,`；同一文件里混用时降级为逐行判断并给出告警
///   * 只取前两列；第三列起的内容会被忽略（Excel 场景由读取层处理）
class TextTableParser {
  const TextTableParser();

  static const int maxLineLength = 2000;

  static const Set<String> _headerWords = {
    'word',
    'words',
    '单词',
    '英文',
    '词汇',
    '英文单词',
  };

  ParsedTable parse(String text, {ImportDelimiter? forcedDelimiter}) {
    final lines = text.split(RegExp(r'\r\n|\n|\r'));
    // 末尾换行会多切出一个空串，不算「空行」，否则统计里会多一行噪声
    if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
    final issues = <RowIssue>[];
    final rows = <RawTableRow>[];
    var skippedEmpty = 0;

    final delimiter = forcedDelimiter ?? _detectDelimiter(lines);
    var headerSkipped = false;
    var headerChecked = false;

    for (var index = 0; index < lines.length; index++) {
      final lineNumber = index + 1;
      final raw = lines[index];
      if (raw.trim().isEmpty) {
        skippedEmpty++;
        continue;
      }
      // 导出 TXT 用 `# 书名` 做分节标记；再次导入时必须跳过，
      // 否则会把「# 四级核心」当成一个单词，备份文件就导不回来了。
      if (raw.trimLeft().startsWith('#')) {
        issues.add(
          RowIssue(
            line: lineNumber,
            code: ImportIssueCode.commentSkipped,
            message: '注释行，已跳过。',
            severity: IssueSeverity.info,
            raw: raw,
          ),
        );
        continue;
      }
      if (raw.length > maxLineLength) {
        issues.add(
          RowIssue(
            line: lineNumber,
            code: ImportIssueCode.rowTooLong,
            message:
                '该行长度 ${raw.length} 字符，超过 $maxLineLength，已跳过。'
                '请检查是否把整段内容粘成了一行。',
            raw: raw,
          ),
        );
        continue;
      }

      final cells = _splitLine(raw, delimiter);
      final cleaned = cells.map((c) => c.trim()).toList(growable: false);

      if (!headerChecked) {
        headerChecked = true;
        if (isHeaderRow(cleaned)) {
          headerSkipped = true;
          issues.add(
            RowIssue(
              line: lineNumber,
              code: ImportIssueCode.headerSkipped,
              message: '已识别并跳过表头行。',
              severity: IssueSeverity.info,
              raw: raw,
            ),
          );
          continue;
        }
      }

      if (cleaned.length > 2 && cleaned.skip(2).any((c) => c.isNotEmpty)) {
        issues.add(
          RowIssue(
            line: lineNumber,
            code: ImportIssueCode.tooManyColumns,
            message: '该行有超过 2 列，已只保留前两列（单词 / 释义）。',
            severity: IssueSeverity.warning,
            raw: raw,
          ),
        );
      }

      rows.add(
        RawTableRow(
          line: lineNumber,
          cells: cleaned.length > 2 ? cleaned.sublist(0, 2) : cleaned,
          raw: raw,
        ),
      );
    }

    return ParsedTable(
      delimiter: delimiter,
      rows: rows,
      issues: issues,
      skippedEmptyRows: skippedEmpty,
      headerSkipped: headerSkipped,
    );
  }

  static bool isHeaderRow(List<String> cells) {
    if (cells.isEmpty) return false;
    final first = cells[0].trim().toLowerCase();
    if (!_headerWords.contains(first)) return false;
    // 单列文件里 "word" 本身可能就是要背的单词，只有明确的中文表头才丢。
    if (cells.length == 1) {
      return const {'单词', '词汇', '英文', '英文单词'}.contains(first);
    }
    // 第二列也必须是「释义」类表头或空，才认定是表头。
    final second = cells[1].trim().toLowerCase();
    return second.isEmpty ||
        second == '释义' ||
        second == 'definition' ||
        second == 'meaning';
  }

  static ImportDelimiter _detectDelimiter(List<String> lines) {
    var considered = 0;
    var tab = 0;
    var pipe = 0;
    var comma = 0;
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      considered++;
      if (line.contains('\t')) tab++;
      if (line.contains('|')) pipe++;
      if (line.contains(',')) comma++;
      if (considered >= 200) break;
    }
    if (considered == 0) return ImportDelimiter.none;
    if (tab / considered >= 0.8) return ImportDelimiter.tab;
    if (pipe / considered >= 0.8) return ImportDelimiter.pipe;
    if (comma / considered >= 0.8) return ImportDelimiter.comma;
    if (tab == 0 && pipe == 0 && comma == 0) return ImportDelimiter.none;
    return ImportDelimiter.mixed;
  }

  static List<String> _splitLine(String line, ImportDelimiter delimiter) {
    switch (delimiter) {
      case ImportDelimiter.tab:
        return _splitAtFirst(line, '\t');
      case ImportDelimiter.pipe:
        return _splitAtFirst(line, '|');
      case ImportDelimiter.comma:
        return _splitCsvLine(line);
      case ImportDelimiter.mixed:
        for (final candidate in const ['\t', '|', ',']) {
          if (line.contains(candidate)) {
            return candidate == ','
                ? _splitCsvLine(line)
                : _splitAtFirst(line, candidate);
          }
        }
        return [line];
      case ImportDelimiter.none:
        return [line];
    }
  }

  /// 只在第一个分隔符处切开，避免释义里出现 `|` 时被截断。
  static List<String> _splitAtFirst(String line, String delimiter) {
    final index = line.indexOf(delimiter);
    if (index < 0) return [line];
    return [line.substring(0, index), line.substring(index + delimiter.length)];
  }

  /// 最小 CSV 解析：支持双引号包裹与 `""` 转义。
  static List<String> _splitCsvLine(String line) {
    final fields = <String>[];
    final buffer = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < line.length && line[i + 1] == '"') {
            buffer.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          buffer.write(ch);
        }
      } else if (ch == '"') {
        inQuotes = true;
      } else if (ch == ',') {
        fields.add(buffer.toString());
        buffer.clear();
      } else {
        buffer.write(ch);
      }
    }
    fields.add(buffer.toString());
    return fields;
  }
}
