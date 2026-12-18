import '../../domain/import/import_models.dart';

/// 纯文本表格解析：粘贴 / TXT / CSV 共用。
///
/// 与 Excel 的边界：
///   * 文本行号 = 物理行号（从 1 开始，空行也占行号）
///   * 分隔符支持 Tab / `|` / `,`；同一文件里混用时降级为逐行判断并给出告警
///   * 只取前两列；第三列起的内容会被忽略（Excel 场景由读取层处理）
///   * 0.8 起：只由标点组成的分隔线与 `# / ##` 显式标题用来划分单元 / 小节，
///     它们不产生词条；单元小节只影响分组展示，出词顺序仍由 position 决定。
class TextTableParser {
  const TextTableParser();

  static const int maxLineLength = 2000;

  /// 长线之间平均不足这么多个词条时，判定长线是「词条分隔」而不是单元分隔。
  static const int minWordsPerLongSeparator = 2;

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

    // 第一遍只做行分类：长线要不要当分隔线，取决于全篇词条密度，必须整体看。
    final scans = <int, _LineScan>{};
    var dataLineCount = 0;
    var longSeparatorCount = 0;
    for (var index = 0; index < lines.length; index++) {
      final trimmed = lines[index].trim();
      if (trimmed.isEmpty) continue;
      final scan = _classify(trimmed);
      scans[index] = scan;
      if (scan.kind == _LineKind.data) {
        dataLineCount++;
      } else if (scan.kind == _LineKind.unitSeparator) {
        longSeparatorCount++;
      }
    }
    // 规则 3：几乎每个词条后面都跟一条长线时，长线是词条分隔，全部忽略。
    final ignoreLongSeparators = longSeparatorCount > 0 &&
        dataLineCount < longSeparatorCount * minWordsPerLongSeparator;
    var ignoredLongSeparators = 0;

    var headerSkipped = false;
    var headerChecked = false;
    var unitIndex = 0;
    var sectionIndex = 0;
    String? unitTitle;
    String? sectionTitle;
    // 标题后面紧跟的纯装饰分隔线（导出时会写）不重复开新组。
    var rowsSinceMarker = 0;
    var lastMarkerWasTitle = false;

    for (var index = 0; index < lines.length; index++) {
      final lineNumber = index + 1;
      final raw = lines[index];
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        skippedEmpty++;
        continue;
      }

      final scan = scans[index]!;
      switch (scan.kind) {
        case _LineKind.bookHeader:
          // `#! 书名` 是整库备份的书籍分隔行，不是单元标题。
          issues.add(
            RowIssue(
              line: lineNumber,
              code: ImportIssueCode.commentSkipped,
              message: '书籍分隔行「${scan.title}」，已跳过。',
              severity: IssueSeverity.info,
              raw: raw,
            ),
          );
          continue;
        case _LineKind.unitTitle:
          unitIndex++;
          unitTitle = scan.title;
          // 小节编号在单元内重新从 0 开始，分组用 (unit, section) 组合
          sectionIndex = 0;
          sectionTitle = null;
          rowsSinceMarker = 0;
          lastMarkerWasTitle = true;
          continue;
        case _LineKind.sectionTitle:
          sectionIndex++;
          sectionTitle = scan.title;
          rowsSinceMarker = 0;
          lastMarkerWasTitle = true;
          continue;
        case _LineKind.unitSeparator:
          if (ignoreLongSeparators) {
            ignoredLongSeparators++;
            continue;
          }
          if (rowsSinceMarker == 0 && lastMarkerWasTitle) continue;
          unitIndex++;
          unitTitle = null;
          sectionIndex = 0;
          sectionTitle = null;
          rowsSinceMarker = 0;
          lastMarkerWasTitle = false;
          continue;
        case _LineKind.sectionSeparator:
          if (rowsSinceMarker == 0 && lastMarkerWasTitle) continue;
          sectionIndex++;
          sectionTitle = null;
          rowsSinceMarker = 0;
          lastMarkerWasTitle = false;
          continue;
        case _LineKind.data:
          break;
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
          unitIndex: unitIndex,
          unitTitle: unitTitle,
          sectionIndex: sectionIndex,
          sectionTitle: sectionTitle,
        ),
      );
      rowsSinceMarker++;
    }

    return ParsedTable(
      delimiter: delimiter,
      rows: rows,
      issues: issues,
      skippedEmptyRows: skippedEmpty,
      headerSkipped: headerSkipped,
      ignoredLongSeparators: ignoredLongSeparators,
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

  /// 行分类：书籍分隔行（`#!`）优先，其次显式标题，
  /// 最后只看「是否纯标点 + 长度」判断分隔线。
  static _LineScan _classify(String trimmed) {
    if (trimmed.startsWith('#!')) {
      return _LineScan(_LineKind.bookHeader, trimmed.substring(2).trim());
    }
    final hashCount = _leadingHashCount(trimmed);
    if (hashCount > 0) {
      final rest = trimmed.substring(hashCount).trim();
      if (rest.isNotEmpty) {
        return hashCount >= 2
            ? _LineScan(_LineKind.sectionTitle, rest)
            : _LineScan(_LineKind.unitTitle, rest);
      }
    }

    final compact = trimmed.replaceAll(RegExp(r'\s+'), '');
    if (compact.length < 3 || !_isPunctuationOnly(compact)) {
      return const _LineScan(_LineKind.data, null);
    }
    return _LineScan(
      _isUnitSeparator(compact) ? _LineKind.unitSeparator : _LineKind.sectionSeparator,
      null,
    );
  }

  static int _leadingHashCount(String line) {
    var count = 0;
    while (count < line.length && line[count] == '#') {
      count++;
    }
    return count;
  }

  /// 纯标点：不含字母 / 数字 / 汉字等有语义字符。
  static bool _isPunctuationOnly(String compact) {
    for (final rune in compact.runes) {
      if (_isWordRune(rune)) return false;
    }
    return true;
  }

  static bool _isWordRune(int rune) {
    if (rune >= 0x30 && rune <= 0x39) return true; // 0-9
    if ((rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A)) {
      return true; // A-Z a-z
    }
    if (rune >= 0xC0 && rune <= 0x2AF) return true; // 拉丁扩展
    if (rune >= 0x370 && rune <= 0x4FF) return true; // 希腊 / 西里尔
    if (rune >= 0x4E00 && rune <= 0x9FFF) return true; // 汉字
    if (rune >= 0x3040 && rune <= 0x30FF) return true; // 日文假名
    if (rune >= 0x3400 && rune <= 0x4DBF) return true; // 扩展 A
    if (rune >= 0xAC00 && rune <= 0xD7AF) return true; // 韩文
    if (rune >= 0x3005 && rune <= 0x3007) return true; // 々〆〇
    if (rune >= 0xFF10 && rune <= 0xFF19) return true; // 全角数字
    if (rune >= 0xFF21 && rune <= 0xFF3A) return true;
    if (rune >= 0xFF41 && rune <= 0xFF5A) return true;
    if (rune >= 0xFF66 && rune <= 0xFF9F) return true; // 半角片假名
    return false;
  }

  /// 单元分隔：`— = * #` 组成，或长度 ≥ 10（`----` 长线也算单元级）。
  static bool _isUnitSeparator(String compact) {
    if (compact.length >= 10) return true;
    const chars = {'—', '－', '=', '*', '#'};
    return compact.split('').every(chars.contains);
  }

  static ImportDelimiter _detectDelimiter(List<String> lines) {
    var considered = 0;
    var tab = 0;
    var pipe = 0;
    var comma = 0;
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      // 分隔线与标题不是数据行，不参与分隔符统计
      if (_classify(line.trim()).kind != _LineKind.data) continue;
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

enum _LineKind {
  data,
  bookHeader,
  unitTitle,
  sectionTitle,
  unitSeparator,
  sectionSeparator,
}

class _LineScan {
  const _LineScan(this.kind, this.title);

  final _LineKind kind;
  final String? title;
}
