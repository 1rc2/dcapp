/// 导入管线依赖的端口：由 data 层实现，domain 只依赖抽象。
library;

abstract interface class LocalDictionaryPort {
  /// 批量查本地词库。返回 wordKey -> 释义文本（多条释义用「；」连接）。
  /// 实现方需自行分块（SQLite 变量数上限），调用方可以一次传 1 万个 key。
  Future<Map<String, String>> lookup(List<String> wordKeys);
}

abstract interface class BookWordIndexPort {
  /// 查询某本词书已存在的 word_key，用于「书内重复」标记。
  Future<Set<String>> existingWordKeys({
    required String wordBookId,
    required Iterable<String> wordKeys,
  });
}
