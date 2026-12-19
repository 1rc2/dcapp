/// 0.14 词汇量快速测评：按词频分 6 档抽样，估算词汇量区间。
///
/// 这是**估算**，不是考试分数：每档按「认识 1 分 / 不确定 0.5 分」折算
/// 该档的掌握比例，再乘该档词库规模，最后给 ±10% 的区间。
library;

/// 内置词库的词频档（按 `entry.freq_rank`，越小越高频）。
class VocabBand {
  const VocabBand({
    required this.index,
    required this.label,
    required this.minRank,
    required this.maxRank,
  });

  final int index;
  final String label;
  final int minRank;
  final int maxRank;
}

const List<VocabBand> vocabBands = [
  VocabBand(index: 0, label: '最高频 1–1,000', minRank: 1, maxRank: 1000),
  VocabBand(index: 1, label: '1,001–2,500', minRank: 1001, maxRank: 2500),
  VocabBand(index: 2, label: '2,501–5,000', minRank: 2501, maxRank: 5000),
  VocabBand(index: 3, label: '5,001–10,000', minRank: 5001, maxRank: 10000),
  VocabBand(index: 4, label: '10,001–20,000', minRank: 10001, maxRank: 20000),
  VocabBand(index: 5, label: '20,001 以上', minRank: 20001, maxRank: 60000),
];

enum VocabAnswer {
  known('known', '认识'),
  unsure('unsure', '不确定'),
  unknown('unknown', '不认识');

  const VocabAnswer(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static VocabAnswer? fromDb(String? value) => switch (value) {
        'known' => VocabAnswer.known,
        'unsure' => VocabAnswer.unsure,
        'unknown' => VocabAnswer.unknown,
        _ => null,
      };
}

class VocabSample {
  const VocabSample({
    required this.word,
    required this.definition,
    required this.bandIndex,
    required this.answer,
  });

  final String word;
  final String definition;
  final int bandIndex;
  final VocabAnswer answer;
}

class VocabBandStat {
  const VocabBandStat({
    required this.band,
    required this.population,
    required this.answered,
    required this.known,
    required this.unsure,
  });

  final VocabBand band;

  /// 该档在词库里的总词数（用于把样本比例放大成词汇量）。
  final int population;
  final int answered;
  final int known;
  final int unsure;

  int get unknown => answered - known - unsure;

  /// 该档掌握比例：认识 1 分、不确定 0.5 分。
  double get mastery =>
      answered == 0 ? 0 : (known + unsure * 0.5) / answered;
}

class VocabEstimate {
  const VocabEstimate({
    required this.low,
    required this.high,
    required this.point,
    required this.known,
    required this.unsure,
    required this.unknown,
    required this.bands,
  });

  final int low;
  final int high;
  final int point;
  final int known;
  final int unsure;
  final int unknown;
  final List<VocabBandStat> bands;

  int get total => known + unsure + unknown;

  String get rangeLabel => '${_format(low)}–${_format(high)}';

  static String _format(int value) {
    final text = value.toString();
    final buffer = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      if (i > 0 && (text.length - i) % 3 == 0) buffer.write(',');
      buffer.write(text[i]);
    }
    return buffer.toString();
  }
}

/// 由 6 档的作答结果估算词汇量。
///
/// population 用词库实际词数，避免把「词库没收录的词」算成不会。
VocabEstimate estimateVocabulary(List<VocabBandStat> bands) {
  var point = 0.0;
  var known = 0;
  var unsure = 0;
  var unknown = 0;
  for (final band in bands) {
    point += band.mastery * band.population;
    known += band.known;
    unsure += band.unsure;
    unknown += band.unknown;
  }
  final low = _floorToHundred(point * 0.9);
  var high = _ceilToHundred(point * 1.1);
  if (high <= low) high = low + 200;
  return VocabEstimate(
    low: low,
    high: high,
    point: point.round(),
    known: known,
    unsure: unsure,
    unknown: unknown,
    bands: List.unmodifiable(bands),
  );
}

int _floorToHundred(double value) {
  if (value <= 0) return 0;
  return (value / 100).floor() * 100;
}

int _ceilToHundred(double value) {
  if (value <= 0) return 0;
  return (value / 100).ceil() * 100;
}

/// 抽样得到的一道题（词 + 释义 + 所属词频档）。
class VocabSampleWord {
  const VocabSampleWord({
    required this.word,
    required this.definition,
    required this.bandIndex,
  });

  final String word;
  final String definition;
  final int bandIndex;
}

/// 一次抽样：30 个词 + 每档在词库里的总词数。
class VocabSampleSet {
  const VocabSampleSet({
    required this.words,
    required this.populations,
  });

  final List<VocabSampleWord> words;

  /// 与 [vocabBands] 下标一一对应的词库词数。
  final List<int> populations;

  int populationOf(int bandIndex) =>
      bandIndex >= 0 && bandIndex < populations.length
          ? populations[bandIndex]
          : 0;
}

class VocabTestRecord {
  const VocabTestRecord({
    required this.id,
    required this.takenAt,
    required this.low,
    required this.high,
    required this.point,
    required this.known,
    required this.unsure,
    required this.unknown,
    required this.bands,
  });

  final String id;
  final DateTime takenAt;
  final int low;
  final int high;
  final int point;
  final int known;
  final int unsure;
  final int unknown;
  final List<VocabBandStat> bands;

  String get rangeLabel => VocabEstimate(
        low: low,
        high: high,
        point: point,
        known: known,
        unsure: unsure,
        unknown: unknown,
        bands: bands,
      ).rangeLabel;
}
