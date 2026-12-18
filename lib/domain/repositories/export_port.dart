/// 导出端口：UI 不直接拼 SQL、不直接写文件。
library;

class ExportOutcome {
  const ExportOutcome({
    required this.path,
    required this.wordCount,
    required this.fileName,
  });

  final String path;
  final int wordCount;
  final String fileName;
}

abstract interface class WordExportPort {
  /// 导出 TXT：每行 `单词|主释义`，UTF-8。
  Future<ExportOutcome> exportTxt({String? bookId});

  /// 导出 Excel：A=单词、B=主释义、C=补充释义、D=主释义来源。
  Future<ExportOutcome> exportXlsx({String? bookId});

  /// 导出 Anki 兼容的 TSV（首列单词、次列释义），作为数据逃生舱：
  /// 万一这个 App 不能用了，用户还能把词表和进度带走。
  Future<ExportOutcome> exportAnkiTsv({String? bookId});

  /// 与 TXT 导出完全一致的文本，供剪贴板复制。
  Future<String> plainText({String? bookId});
}
