import 'dart:io';
import 'dart:isolate';

import 'package:pdfrx_engine/pdfrx_engine.dart';

/// PDF 词表解析失败的原因。
enum PdfImportError {
  encrypted,
  corrupt,
  pageLimit,
  sizeLimit,
  noTextLayer,
  emptyRows,
}

class PdfImportException implements Exception {
  const PdfImportException(this.error, this.message);

  final PdfImportError error;
  final String message;

  @override
  String toString() => 'PdfImportException($error): $message';
}

/// 解析出的一条词条（序号 | 单词 | 释义）。
class PdfWordEntry {
  const PdfWordEntry({
    required this.index,
    required this.word,
    required this.definition,
    required this.page,
    this.unitIndex = 0,
    this.unitTitle,
    this.sectionIndex = 0,
    this.sectionTitle,
  });

  /// PDF 中的序号（1 起）；原文没有序号列时为 null。
  final int? index;
  final String word;
  final String definition;
  final int page;

  /// 单元 / 小节归属（只影响分组展示，顺序仍按解析顺序）。
  final int unitIndex;
  final String? unitTitle;
  final int sectionIndex;
  final String? sectionTitle;
}

/// 一页文本块（PDFium 的 fragments 坐标，原点左下、y 向上）。
class PdfTextBlock {
  const PdfTextBlock({
    required this.text,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;
}

class PdfParseStats {
  const PdfParseStats({
    required this.pages,
    required this.emptyTextPages,
    required this.rows,
    required this.seqGaps,
    required this.seqDuplicates,
    required this.rowsWithoutDefinition,
    required this.elapsed,
    this.title,
    this.declaredCount,
    this.unitCount = 0,
    this.sectionCount = 0,
  });

  final int pages;
  final int emptyTextPages;
  final int rows;
  final int seqGaps;
  final int seqDuplicates;
  final int rowsWithoutDefinition;
  final Duration elapsed;

  /// 首页页眉标题，如「U1 L1、L2、L3、L4全部单词图书顺序」。
  final String? title;

  /// 页眉声明的「共 N 词」；没有声明时为 null。
  final int? declaredCount;
  final int unitCount;
  final int sectionCount;
}

class PdfParseResult {
  const PdfParseResult({
    required this.entries,
    required this.stats,
    required this.warnings,
    this.error,
    this.errorMessage,
  });

  final List<PdfWordEntry> entries;
  final PdfParseStats stats;
  final List<String> warnings;

  /// 失败时带回错误码与文案（避免跨 isolate 抛自定义异常）。
  final PdfImportError? error;
  final String? errorMessage;
}

class _TextFragment {
  const _TextFragment(this.text, this.left, this.top, this.right, this.bottom);

  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;

  double get cx => (left + right) / 2;
}

class _TextLine {
  const _TextLine(this.y, this.text);

  final double y;
  final String text;
}

class _RawEntry {
  const _RawEntry({
    required this.index,
    required this.word,
    required this.definition,
    required this.page,
    required this.y,
  });

  final int? index;
  final String word;
  final String definition;
  final int page;
  final double y;
}

class _PageEntry {
  const _PageEntry(this.entry, this.sectionIndex, this.sectionTitle);

  final _RawEntry entry;
  final int sectionIndex;
  final String? sectionTitle;
}

class _SectionMarker {
  const _SectionMarker(this.y, this.title);

  final double y;
  final String title;
}

/// PDF「序号｜单词｜释义」表格解析（只读内嵌文本层，不渲染页面）。
///
/// 算法沿用 pdf-poc 原型：文本块坐标 → 页眉过滤 → 双栏识别 → 列边界 →
/// 序号锚点与释义行动态规划对齐 → 跨行拼接。额外补两项归属：
///   * 单元：从每页页眉的 `U1` / `U18` 提取，按页切换；
///   * 小节：只有表格区域内出现独立的小节标题行（如 `aa~dd`）才切分；
///     页眉只列名字、表内没有边界时不硬凑。
class PdfWordTableParser {
  const PdfWordTableParser();

  static const int maxBytes = 30 * 1024 * 1024;
  static const int maxPages = 100;

  /// 只做「一页文本块 → 词条」的版式解析（不碰 PDFium）。
  ///
  /// 生产路径由 [parseFile] 从 PDF 取块后调用同一段逻辑；测试用真实 PDF 的
  /// 文本块固件（u1/u18_fragments.json）回放，保证 CI 里没有原生库也能验版式。
  static List<PdfWordEntry> layoutPageBlocks({
    required List<PdfTextBlock> blocks,
    required double pageWidth,
    required int pageNo,
  }) {
    final fragments = <_TextFragment>[
      for (final block in blocks)
        if (block.text.replaceAll('\n', '').isNotEmpty)
          _TextFragment(block.text, block.left, block.top, block.right, block.bottom),
    ];
    final page = const PdfWordTableParser()._parsePage(fragments, pageWidth, pageNo);
    return [
      for (final entry in page)
        PdfWordEntry(
          index: entry.entry.index,
          word: entry.entry.word,
          definition: entry.entry.definition,
          page: pageNo,
          sectionIndex: entry.sectionIndex,
          sectionTitle: entry.sectionTitle,
        ),
    ];
  }

  /// 在后台 isolate 解析，主线程只等结果。
  static Future<PdfParseResult> parseInIsolate(
    String path, {
    String? cacheDirectory,
    String? pdfiumModulePath,
  }) {
    return Isolate.run(
      () => const PdfWordTableParser().parseFile(
        path,
        cacheDirectory: cacheDirectory,
        pdfiumModulePath: pdfiumModulePath,
      ),
    );
  }

  Future<PdfParseResult> parseFile(
    String path, {
    String? cacheDirectory,
    String? pdfiumModulePath,
    void Function(int, int)? onPage,
  }) async {
    final stopwatch = Stopwatch()..start();
    final file = File(path);
    if (!await file.exists()) {
      return _failure(PdfImportError.corrupt, '文件不存在或已被移动，请重新选择。');
    }
    if (await file.length() > maxBytes) {
      return _failure(
        PdfImportError.sizeLimit,
        'PDF 超过 ${maxBytes ~/ (1024 * 1024)}MB，暂不支持。请拆分后分批导入。',
      );
    }
    // 每个 isolate 各自初始化 PDFium；cache 目录显式给可写路径，避免 Android 上 HOME 不可用。
    // pdfiumModulePath 只在桌面测试时指定（真机走插件自带的原生库）。
    Pdfrx.pdfiumModulePath ??= pdfiumModulePath;
    await pdfrxInitialize(tmpPath: cacheDirectory);

    PdfDocument document;
    try {
      document = await PdfDocument.openFile(path);
    } on PdfPasswordException {
      return _failure(PdfImportError.encrypted, '这个 PDF 有密码保护，请先取消密码再导入。');
    } on Object catch (error) {
      if (error.toString().toLowerCase().contains('password')) {
        return _failure(PdfImportError.encrypted, '这个 PDF 有密码保护，请先取消密码再导入。');
      }
      return _failure(PdfImportError.corrupt, '这个 PDF 打不开，可能已损坏或不是 PDF 文件。');
    }

    final warnings = <String>[];
    final raw = <_PageEntry>[];
    final pageTitles = <int, String?>{};
    var emptyTextPages = 0;
    String? title;
    int? declaredCount;
    var pageCount = 0;
    try {
      pageCount = document.pages.length;
      if (pageCount > maxPages) {
        return _failure(
          PdfImportError.pageLimit,
          'PDF 共 $pageCount 页，超过 $maxPages 页上限。请按单元拆分后再导入。',
        );
      }
      if (pageCount == 0) {
        return _failure(PdfImportError.corrupt, 'PDF 没有任何页面，文件可能已损坏。');
      }
      for (var i = 0; i < pageCount; i++) {
        final page = document.pages[i];
        final structured = await page.loadStructuredText();
        final firstLine = structured.fullText.split('\n').first.trim();
        pageTitles[i] = unitFromTitle(firstLine);
        if (i == 0) {
          final countMatch = RegExp(r'共\s*(\d+)\s*词').firstMatch(firstLine);
          if (countMatch != null) declaredCount = int.tryParse(countMatch.group(1)!);
          title = firstLine
              .replaceAll(RegExp(r'共\s*\d+\s*词'), '')
              .replaceAll(RegExp(r'\s*\d+\s*/\s*\d+\s*$'), '')
              .trim();
          if (title.isEmpty) title = null;
        }
        final fragments = <_TextFragment>[
          for (final f in structured.fragments)
            if (f.text.replaceAll('\n', '').isNotEmpty)
              _TextFragment(f.text, f.bounds.left, f.bounds.top, f.bounds.right, f.bounds.bottom),
        ];
        if (fragments.every((f) => f.text.trim().isEmpty)) {
          emptyTextPages++;
          warnings.add('第 ${i + 1} 页没有文本层（可能是扫描件），已跳过。');
          continue;
        }
        raw.addAll(_parsePage(fragments, page.width, i + 1));
        onPage?.call(i + 1, pageCount);
      }
    } on Object catch (error) {
      return _failure(PdfImportError.corrupt, '解析 PDF 时出错，文件可能已损坏。$error');
    } finally {
      await document.dispose();
    }

    if (raw.isEmpty) {
      if (emptyTextPages > 0) {
        return _failure(
          PdfImportError.noTextLayer,
          '这是扫描版 PDF（没有文本层），暂不支持。请用文字版 PDF，或改用粘贴 / TXT 导入。',
        );
      }
      return _failure(
        PdfImportError.emptyRows,
        '没有识别到「序号｜单词｜释义」表格，请确认是文字版词表 PDF。',
      );
    }

    // 序号连续性
    final seen = <int>{};
    int? prev;
    var gaps = 0;
    var duplicates = 0;
    var withoutDefinition = 0;
    for (final pageEntry in raw) {
      final entry = pageEntry.entry;
      if (entry.definition.trim().isEmpty) withoutDefinition++;
      if (entry.index == null) continue;
      final index = entry.index!;
      if (!seen.add(index)) duplicates++;
      if (prev != null && index != prev + 1) {
        gaps++;
        warnings.add('序号不连续：$prev → $index（第 ${entry.page} 页）');
      }
      prev = index;
    }
    if (withoutDefinition > 0) {
      warnings.add('有 $withoutDefinition 条没有解析到释义，可在预览页补全。');
    }
    if (declaredCount != null && declaredCount != raw.length) {
      warnings.add('页眉声明共 $declaredCount 词，实际解析 ${raw.length} 条，请人工核对。');
    }

    // 单元：按页取页眉的 U1/U18，连续同名合并为一个单元
    final entries = <PdfWordEntry>[];
    var unitIndex = -1;
    String? currentUnit;
    for (final pageEntry in raw) {
      final entry = pageEntry.entry;
      final unit = pageTitles[entry.page - 1];
      if (unit != null && unit != currentUnit) {
        unitIndex++;
        currentUnit = unit;
      }
      entries.add(
        PdfWordEntry(
          index: entry.index,
          word: entry.word,
          definition: entry.definition,
          page: entry.page,
          unitIndex: unitIndex < 0 ? 0 : unitIndex,
          unitTitle: unit ?? currentUnit,
          sectionIndex: pageEntry.sectionIndex,
          sectionTitle: pageEntry.sectionTitle,
        ),
      );
    }
    final sections = <String>{
      for (final entry in entries)
        if (entry.sectionIndex > 0) '${entry.unitIndex}/${entry.sectionIndex}',
    };

    stopwatch.stop();
    return PdfParseResult(
      entries: entries,
      stats: PdfParseStats(
        pages: pageCount,
        emptyTextPages: emptyTextPages,
        rows: entries.length,
        seqGaps: gaps,
        seqDuplicates: duplicates,
        rowsWithoutDefinition: withoutDefinition,
        elapsed: stopwatch.elapsed,
        title: title,
        declaredCount: declaredCount,
        unitCount: entries.isEmpty ? 0 : entries.map((e) => e.unitIndex).toSet().length,
        sectionCount: sections.length,
      ),
      warnings: warnings,
    );
  }

  static PdfParseResult _failure(PdfImportError error, String message) {
    return PdfParseResult(
      entries: const [],
      stats: const PdfParseStats(
        pages: 0,
        emptyTextPages: 0,
        rows: 0,
        seqGaps: 0,
        seqDuplicates: 0,
        rowsWithoutDefinition: 0,
        elapsed: Duration.zero,
      ),
      warnings: [message],
      error: error,
      errorMessage: message,
    );
  }

  /// 从页眉标题里取单元名：`U1 L1…` → `U1`；没有 `U数字` 时为 null。
  static String? unitFromTitle(String title) {
    final match = RegExp(r'^\s*U\s*(\d{1,2})(?!\d)').firstMatch(title.toUpperCase());
    if (match == null) return null;
    return 'U${int.parse(match.group(1)!)}';
  }

  // ---------------------------------------------------------------------------
  // 页面解析
  // ---------------------------------------------------------------------------

  List<_PageEntry> _parsePage(List<_TextFragment> all, double pageWidth, int pageNo) {
    var fragments = List<_TextFragment>.of(all);

    // 页眉 / 页脚：以最靠上的序号行为基准，上方 25pt 内全部丢弃
    double tableTop = double.negativeInfinity;
    for (final f in fragments) {
      if (_digits.hasMatch(f.text.trim()) && f.cx < pageWidth * 0.25 && f.top > tableTop) {
        tableTop = f.top;
      }
    }
    if (tableTop > double.negativeInfinity) {
      fragments = fragments.where((f) => f.top <= tableTop + 25).toList();
    }

    // 小节标题行：整行只有一个区间（如 `aa~dd`），既不是单词也不是释义
    final markers = <_SectionMarker>[];
    fragments = fragments.where((f) {
      final text = f.text.trim();
      if (_isSectionHeading(text)) {
        markers.add(_SectionMarker(f.top, text));
        return false;
      }
      return true;
    }).toList();
    markers.sort((a, b) => b.y.compareTo(a.y));

    final results = <_RawEntry>[];
    final hasSeqLeft = _hasSeqColumn(fragments, 0, pageWidth / 2);
    final hasSeqRight = _hasSeqColumn(fragments, pageWidth / 2, pageWidth);
    final bands = hasSeqLeft && hasSeqRight
        ? [(0.0, pageWidth / 2), (pageWidth / 2, pageWidth)]
        : [(0.0, pageWidth)];
    for (final (leftBound, rightBound) in bands) {
      final half = fragments.where((f) => f.cx >= leftBound && f.cx < rightBound).toList();
      if (half.isEmpty) continue;
      results.addAll(_parseHalfPage(half, leftBound, rightBound, pageNo));
    }

    // 小节归属：取条目上方（y 更大）的标题数作为小节序号，最近的标题作文本
    return [
      for (final entry in results)
        () {
          final above = markers.where((m) => m.y > entry.y).toList();
          return _PageEntry(
            entry,
            above.length,
            above.isEmpty ? null : above.last.title,
          );
        }(),
    ];
  }

  static bool _isSectionHeading(String text) {
    return RegExp(r'^[a-z]{2}\s*[~～\-]\s*[a-z]{2}(\s*[、,，]\s*[a-z]{2}\s*[~～\-]\s*[a-z]{2})*$')
        .hasMatch(text);
  }

  bool _hasSeqColumn(List<_TextFragment> frags, double left, double right) {
    return frags.any(
      (f) =>
          _digits.hasMatch(f.text.trim()) &&
          f.cx >= left &&
          f.cx < right &&
          f.left < left + 90,
    );
  }

  /// 半页解析：按行聚合后，把释义行动态规划分配给序号锚点。
  List<_RawEntry> _parseHalfPage(
    List<_TextFragment> frags,
    double leftBound,
    double rightBound,
    int pageNo,
  ) {
    var lines = _groupLines(frags);
    lines = lines.where((line) {
      final texts = line.map((f) => f.text.trim()).toSet();
      return !texts.containsAll(_headerWords);
    }).toList();
    if (lines.isEmpty) return const [];

    double seqRight = double.negativeInfinity;
    for (final f in frags) {
      if (_digits.hasMatch(f.text.trim()) && f.left < leftBound + 90 && f.right > seqRight) {
        seqRight = f.right;
      }
    }
    if (seqRight == double.negativeInfinity) return const [];

    final bodyFrags = [for (final line in lines) ...line];
    final leftCount = <double, int>{};
    for (final f in bodyFrags) {
      if (f.left <= seqRight + 30 || _digits.hasMatch(f.text.trim())) continue;
      final key = (f.left * 2).roundToDouble() / 2;
      leftCount[key] = (leftCount[key] ?? 0) + 1;
    }
    double? defLeft;
    var best = 0;
    leftCount.forEach((x, c) {
      if (x > leftBound + 100 && c > best) {
        best = c;
        defLeft = x;
      }
    });
    if (defLeft == null || best < 2) {
      final candidates = bodyFrags
          .where((f) => f.left > seqRight + 90 && !_digits.hasMatch(f.text.trim()))
          .map((f) => f.left)
          .toList()
        ..sort();
      defLeft = candidates.isNotEmpty ? candidates.first : seqRight + 90;
    }

    final anchorY = <double>[];
    final anchorIndex = <int?>[];
    final anchorWords = <String>[];
    final defLines = <_TextLine>[];

    for (final line in lines) {
      final sorted = List<_TextFragment>.of(line)..sort((a, b) => a.left.compareTo(b.left));
      _TextFragment? seq;
      for (final f in sorted) {
        if (_digits.hasMatch(f.text.trim()) && f.right <= seqRight + 1.5) {
          seq = f;
          break;
        }
      }
      final wordTokens = <_TextFragment>[];
      final defTokens = <_TextFragment>[];
      for (final f in sorted) {
        if (identical(f, seq)) continue;
        (f.cx < defLeft! ? wordTokens : defTokens).add(f);
      }
      if (seq != null) {
        anchorY.add(_lineY(sorted));
        anchorIndex.add(int.tryParse(seq.text.trim()));
        anchorWords.add(_concat(wordTokens).trim());
      } else if (wordTokens.isNotEmpty && anchorWords.isNotEmpty) {
        anchorWords[anchorWords.length - 1] =
            _joinLines([anchorWords.last, _concat(wordTokens).trim()]);
      }
      if (defTokens.isNotEmpty) {
        defLines.add(_TextLine(_lineY(sorted), _concat(defTokens).trim()));
      }
    }
    if (anchorY.isEmpty) return const [];

    final assign = _assignLinesToRows(anchorY, defLines);
    final out = <_RawEntry>[];
    for (var i = 0; i < anchorY.length; i++) {
      final range = assign[i];
      final definition = _joinLines([
        for (var k = range.$1; k < range.$2; k++) defLines[k].text,
      ]).trim();
      final word = anchorWords[i];
      if (word.isEmpty) continue;
      out.add(
        _RawEntry(
          index: anchorIndex[i],
          word: word,
          definition: definition,
          page: pageNo,
          y: anchorY[i],
        ),
      );
    }
    return out;
  }

  /// 返回每个锚点分到的释义行区间 [start, end)。
  static List<(int, int)> _assignLinesToRows(List<double> anchors, List<_TextLine> lines) {
    final r = anchors.length;
    final l = lines.length;
    const emptyPenalty = 20.0;
    final dp = List.generate(r + 1, (_) => List<double>.filled(l + 1, double.infinity));
    final from = List.generate(r + 1, (_) => List<int>.filled(l + 1, 0));
    dp[0][0] = 0;
    for (var i = 1; i <= r; i++) {
      for (var j = 0; j <= l; j++) {
        for (var k = 0; k <= j; k++) {
          if (dp[i - 1][k] == double.infinity) continue;
          var cost = emptyPenalty;
          if (j > k) {
            cost = 0;
            for (var t = k; t < j; t++) {
              cost += (lines[t].y - anchors[i - 1]).abs();
            }
          }
          final total = dp[i - 1][k] + cost;
          if (total < dp[i][j]) {
            dp[i][j] = total;
            from[i][j] = k;
          }
        }
      }
    }
    final ranges = List<(int, int)>.filled(r, (0, 0));
    var j = l;
    for (var i = r; i >= 1; i--) {
      final k = from[i][j];
      ranges[i - 1] = (k, j);
      j = k;
    }
    return ranges;
  }

  static List<List<_TextFragment>> _groupLines(List<_TextFragment> frags) {
    final sorted = List<_TextFragment>.of(frags)..sort((a, b) => b.top.compareTo(a.top));
    final lines = <List<_TextFragment>>[];
    for (final f in sorted) {
      if (lines.isEmpty || (lines.last.first.top - f.top).abs() > 2.0) {
        lines.add(<_TextFragment>[f]);
      } else {
        lines.last.add(f);
      }
    }
    return lines;
  }

  static double _lineY(List<_TextFragment> line) {
    var sum = 0.0;
    for (final f in line) {
      sum += f.top;
    }
    return sum / line.length;
  }

  static String _concat(List<_TextFragment> tokens) {
    final buffer = StringBuffer();
    for (final f in tokens) {
      buffer.write(f.text);
    }
    return buffer.toString();
  }

  /// 跨行拼接：中文/标点相邻不补空格，其余补一个空格。
  static String _joinLines(List<String> parts) {
    final buffer = StringBuffer();
    for (final part in parts) {
      if (part.isEmpty) continue;
      if (buffer.isEmpty) {
        buffer.write(part);
        continue;
      }
      final prev = String.fromCharCode(buffer.toString().runes.last);
      final next = String.fromCharCode(part.runes.first);
      final noSpace = _isCjk(prev) && _isCjk(next) ||
          _isPunct(prev) ||
          _isPunct(next) ||
          prev == '-' ||
          prev == ' ';
      if (!noSpace) buffer.write(' ');
      buffer.write(part);
    }
    return buffer.toString();
  }

  static bool _isPunct(String ch) {
    const punct = '()[]{},;:.!?、，。；：！？…—–~·「」『』【】（）《》“”‘’';
    return punct.contains(ch);
  }

  static bool _isCjk(String ch) {
    final c = ch.runes.first;
    return (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF);
  }

  static final RegExp _digits = RegExp(r'^\d{1,3}$');
  static const Set<String> _headerWords = {'序号', '单词', '释义'};
}
