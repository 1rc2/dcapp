/// 0.13 内容线：例句 / 词组 / 词根。
///
/// 三张表彼此独立，都只做展示，不参与任何调度或统计；
/// 例句与词组按 word_key 归属，词根按词形匹配（见 [matchRoots]）。
library;

class ExampleSentence {
  const ExampleSentence({
    required this.wordKey,
    required this.textEn,
    required this.textZh,
    required this.source,
    required this.license,
    this.sourceUrl,
  });

  final String wordKey;
  final String textEn;
  final String textZh;
  final String source;
  final String license;
  final String? sourceUrl;

  /// 界面上的许可标签：`Tatoeba · CC BY 2.0 FR`。
  String get attribution => '$source · $license';
}

class WordPhrase {
  const WordPhrase({
    required this.wordKey,
    required this.phrase,
    required this.meaning,
    required this.source,
  });

  final String wordKey;
  final String phrase;
  final String meaning;
  final String source;
}

class WordRoot {
  const WordRoot({
    required this.root,
    required this.meaning,
    this.note,
    this.examples,
    this.variants = const [],
  });

  final String root;
  final String meaning;
  final String? note;
  final String? examples;

  /// 供词形匹配的变体（不含连字符），如 `ab`、`abs`。
  final List<String> variants;

  String get exampleLabel => examples ?? '';
}

/// 一个词的展示内容；三项都可能为空。
class WordContent {
  const WordContent({
    this.examples = const [],
    this.phrases = const [],
    this.roots = const [],
  });

  final List<ExampleSentence> examples;
  final List<WordPhrase> phrases;
  final List<WordRoot> roots;

  bool get isEmpty => examples.isEmpty && phrases.isEmpty && roots.isEmpty;
}

/// 词根匹配：3 个字母以上的变体才按前缀匹配，5 个字母以上才允许出现在词中。
///
/// 2 个字母的前缀误判率太高（un- 会命中 under），4 个字母的 port 会命中
/// important；宁可不显示，也不给用户错误的词根。
List<WordRoot> matchRoots(
  Iterable<WordRoot> roots,
  String word, {
  int limit = 3,
}) {
  final key = word.toLowerCase();
  if (key.isEmpty) return const [];
  final matched = <WordRoot>[];
  for (final root in roots) {
    for (final variant in root.variants) {
      if (variant.length < 3) continue;
      final hit =
          key.startsWith(variant) ||
          (variant.length >= 5 && key.contains(variant));
      if (hit) {
        matched.add(root);
        break;
      }
    }
    if (matched.length >= limit) break;
  }
  return List<WordRoot>.unmodifiable(matched);
}

abstract interface class WordContentRepository {
  /// 首次使用前把内容 asset 幂等铺进主库；已铺过立即返回。
  Future<void> ensureSeeded();

  /// 某个词的例句 / 词组 / 词根；没有内容返回空对象，不抛「未找到」。
  Future<WordContent> forWord(String wordKey);

  /// 0.15 批量取每词第一条例句（wordKey → 例句）。
  ///
  /// 例句填空与中译英出题要用；没有例句的词不出现在返回里，
  /// 调用方据此跳过这道题，不能因此少出题或卡住。
  Future<Map<String, WordExample>> firstExamplesFor(Iterable<String> wordKeys);

  /// 已铺开的条数（关于页展示，也用于自检）。
  Future<ContentStats> stats();
}

class ContentStats {
  const ContentStats({
    required this.examples,
    required this.phrases,
    required this.roots,
  });

  final int examples;
  final int phrases;
  final int roots;

  static const empty = ContentStats(examples: 0, phrases: 0, roots: 0);
}

/// 0.15 出题用的一条例句（每词只取第一条）。
class WordExample {
  const WordExample({required this.textEn, required this.textZh});

  final String textEn;
  final String textZh;
}
