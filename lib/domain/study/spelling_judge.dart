/// 拼写题判定（纯领域，测试局与刷题局共用同一口径）。
///
/// 口径（产品定稿）：
///   * 归一化后完全一致 → 正确，可记「认识」（大小写、首尾空格、多余空格、
///     全角空格、弯引号、长短破折号都不影响）；
///   * 只有连字符 / 空格写法差异（`ice cream` vs `ice-cream`）→ 近似正确，
///     判对但 rating 记「模糊」；
///   * 少字母、字母错序、多字母、换字母 → 错，不做错字容错。
///
/// 归一化不删撇号/连字符：`dont` 与 `don't` 不能被当成同一个词。
library;

/// 超长粘贴直接判错，避免在 UI 线程上做无意义的距离矩阵。
const int maxSpellingInputLength = 64;

class SpellingJudgement {
  const SpellingJudgement({
    required this.correct,
    required this.nearMiss,
    required this.distance,
  });

  /// 是否判对（近似正确也算对）。
  final bool correct;

  /// 近似正确：只差连字符 / 空格写法，判对但最高记「模糊」。
  final bool nearMiss;

  /// 编辑距离；空输入或超长时为 -1，完全一致时为 0。
  /// 只用于诊断与测试，不参与对错判定。
  final int distance;

  /// 判对且不是近似正确：可以记「认识」。
  bool get exact => correct && !nearMiss;
}

String normalizeSpelling(String value) => value
    .replaceAll(RegExp(r'[\u00A0\u3000]'), ' ')
    .replaceAll('’', "'")
    .replaceAll('‘', "'")
    .replaceAll('–', '-')
    .replaceAll('—', '-')
    .trim()
    .replaceAll(RegExp(r'\s+'), ' ')
    .toLowerCase();

/// 只看「字母与撇号」的宽松归一化：去掉所有空格与连字符。
///
/// 用途仅限比较连字符/空格写法差异，不用来容忍错字。
String normalizeSpellingLoose(String value) =>
    normalizeSpelling(value).replaceAll(RegExp(r"[\s\-]"), '');

/// 统一拼写判分：刷题局与测试局都调用这里，避免同一处拼写两个口径。
SpellingJudgement judgeSpelling({
  required String expected,
  required String input,
}) {
  final target = normalizeSpelling(expected);
  final actual = normalizeSpelling(input);
  if (actual.isEmpty || target.isEmpty) {
    return const SpellingJudgement(
      correct: false,
      nearMiss: false,
      distance: -1,
    );
  }
  if (actual == target) {
    return const SpellingJudgement(correct: true, nearMiss: false, distance: 0);
  }
  if (actual.length > maxSpellingInputLength) {
    return const SpellingJudgement(
      correct: false,
      nearMiss: false,
      distance: -1,
    );
  }
  final distance = damerauDistance(target, actual);
  // 只有「去掉空格/连字符后完全一致」才算近似正确；
  // 只是编辑距离小（少字母、错序、多字母）一律判错。
  if (normalizeSpellingLoose(actual) == normalizeSpellingLoose(target)) {
    return SpellingJudgement(correct: true, nearMiss: true, distance: distance);
  }
  return SpellingJudgement(correct: false, nearMiss: false, distance: distance);
}

/// Damerau-Levenshtein 编辑距离（仅诊断用）。
int damerauDistance(String a, String b) {
  final rows = a.length + 1;
  final cols = b.length + 1;
  final d = List.generate(rows, (_) => List<int>.filled(cols, 0));
  for (var i = 0; i < rows; i++) {
    d[i][0] = i;
  }
  for (var j = 0; j < cols; j++) {
    d[0][j] = j;
  }
  for (var i = 1; i < rows; i++) {
    for (var j = 1; j < cols; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      var value = _min3(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost);
      if (i > 1 &&
          j > 1 &&
          a.codeUnitAt(i - 1) == b.codeUnitAt(j - 2) &&
          a.codeUnitAt(i - 2) == b.codeUnitAt(j - 1)) {
        value = value < d[i - 2][j - 2] + 1 ? value : d[i - 2][j - 2] + 1;
      }
      d[i][j] = value;
    }
  }
  return d[a.length][b.length];
}

int _min3(int a, int b, int c) {
  final ab = a < b ? a : b;
  return ab < c ? ab : c;
}
