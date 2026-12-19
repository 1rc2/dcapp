/// 搜索领域模型与仓储契约（P0：英文完全/前缀/包含 + 中文释义包含）。
///
/// 排序必须确定：匹配层级 → 是否在计划中的词书 → 词频 → 字母序。
/// 不做拼音、不做分词、不做自动纠错；无结果时只给一个近似候选提示。
library;

/// 匹配层级，数值越小越靠前。
enum SearchMatchKind {
  exact(0, '完全匹配'),
  prefix(1, '前缀匹配'),
  contains(2, '包含匹配'),
  definition(3, '释义匹配');

  const SearchMatchKind(this.rank, this.label);

  final int rank;
  final String label;
}

class SearchBookRef {
  const SearchBookRef({required this.id, required this.title});

  final String id;
  final String title;
}

class SearchHit {
  const SearchHit({
    required this.wordKey,
    required this.word,
    this.phonetic,
    this.definitions = const [],
    this.matchKind = SearchMatchKind.contains,
    this.fromDictionary = false,
    this.freqRank,
    this.officialBooks = const [],
    this.planBookNames = const [],
    this.learnedBookNames = const [],
    this.cutBookNames = const [],
  });

  final String wordKey;
  final String word;
  final String? phonetic;

  /// 主释义在前。官方词条在前，用户自定义释义追加在后。
  final List<String> definitions;
  final SearchMatchKind matchKind;

  /// true = 命中内置词库（带「内置词库」标签）。
  final bool fromDictionary;
  final int? freqRank;

  /// 该词所属官方词书（即使未加入计划）。
  final List<SearchBookRef> officialBooks;

  /// 已加入计划且包含该词的词书名（计划排序用）。
  final List<String> planBookNames;

  /// 其中已学过的词书名（结果行显示「已在《四级》学过」）。
  final List<String> learnedBookNames;

  /// 0.12：这个词在哪些计划词书里被「斩掉」。斩词不删除词条，
  /// 所以搜索仍然能搜到，这里只用于展示状态。
  final List<String> cutBookNames;

  bool get inPlan => planBookNames.isNotEmpty;

  bool get isCut => cutBookNames.isNotEmpty;

  String get primaryDefinition => definitions.isEmpty ? '' : definitions.first;

  SearchHit merge(SearchHit other) {
    final mergedDefinitions = <String>[...definitions];
    for (final text in other.definitions) {
      if (!mergedDefinitions.contains(text)) mergedDefinitions.add(text);
    }
    return SearchHit(
      wordKey: wordKey,
      word: word,
      phonetic: phonetic ?? other.phonetic,
      definitions: mergedDefinitions,
      matchKind: matchKind.rank <= other.matchKind.rank ? matchKind : other.matchKind,
      fromDictionary: fromDictionary || other.fromDictionary,
      freqRank: freqRank ?? other.freqRank,
      officialBooks: officialBooks,
      planBookNames: {...planBookNames, ...other.planBookNames}.toList(growable: false),
      learnedBookNames: {...learnedBookNames, ...other.learnedBookNames}.toList(growable: false),
      cutBookNames: {...cutBookNames, ...other.cutBookNames}.toList(growable: false),
    );
  }

  /// 确定性排序：层级 → 在计划 → 词频 → 字母序。
  static int compare(SearchHit a, SearchHit b) {
    final byKind = a.matchKind.rank.compareTo(b.matchKind.rank);
    if (byKind != 0) return byKind;
    final byPlan = (a.inPlan ? 0 : 1).compareTo(b.inPlan ? 0 : 1);
    if (byPlan != 0) return byPlan;
    final byFreq = (a.freqRank ?? 1 << 30).compareTo(b.freqRank ?? 1 << 30);
    if (byFreq != 0) return byFreq;
    return a.wordKey.compareTo(b.wordKey);
  }
}

/// 归一化后的查询词。
class SearchQuery {
  const SearchQuery._({required this.key, required this.compact, required this.isEmpty});

  factory SearchQuery.parse(String raw) {
    final key = normalizeSearchKey(raw);
    return SearchQuery._(
      key: key,
      compact: key.replaceAll(RegExp(r'[\s\-]'), ''),
      isEmpty: key.isEmpty,
    );
  }

  /// 小写、全角转半角、合并空白后的检索键。
  final String key;

  /// 去掉空格与连字符的键（`ice cream` = `icecream`）。
  final String compact;
  final bool isEmpty;

  /// 只有中文查询才做「释义包含」，避免英文 a/adj. 之类噪声把结果挤满。
  bool get hasChinese => RegExp(r'[\u4e00-\u9fa5]').hasMatch(key);

  /// 全角转半角、去零宽、合并空白、转小写。
  static String normalizeSearchKey(String raw) {
    final buffer = StringBuffer();
    for (final rune in raw.replaceAll(RegExp('[\u200B-\u200D\uFEFF]'), '').runes) {
      if (rune == 0x3000) {
        buffer.writeCharCode(0x20);
      } else if (rune >= 0xFF01 && rune <= 0xFF5E) {
        buffer.writeCharCode(rune - 0xFEE0);
      } else {
        buffer.writeCharCode(rune);
      }
    }
    return buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
  }
}

abstract interface class SearchRepository {
  /// 搜索。
  ///
  /// [bookId]：限定某本已加入计划的词书（词书详情内搜索）；
  /// [sourceBookId]：限定某本官方词书（词书库/搜索 chips，未加入计划也可用）；
  /// [userBooksOnly]：只搜「我的词书」（全局搜索的 chips）。
  Future<List<SearchHit>> search(
    SearchQuery query, {
    String? bookId,
    String? sourceBookId,
    bool userBooksOnly = false,
    int limit = 200,
  });

  /// 无结果时的近似候选（编辑距离 ≤2、长度差 ≤2）。
  Future<String?> suggest(String rawQuery);

  /// 用该词新建一本个人词书，返回新词书 id（预填 1 词）。
  Future<String> createBookWithWord(SearchHit hit, {String? name});
}
