/// 拼写题判定（纯领域，便于覆盖边界）。
///
/// 口径：
///   * 归一化后完全一致 → 正确（大小写、首尾空格、全角空格、弯引号、长短破折号不影响）；
///   * 只差 1~2 个字母（按词长分级）→ 仍算「认识」，但由调用方给 q=3 的保守间隔；
///   * 其余 → 错误。
/// 归一化不删撇号/连字符：`dont` 与 `don't` 不能被当成同一个词。
library;

/// 超长粘贴直接判错，避免 O(n×m) 距离矩阵在 UI 线程上占内存。
const int maxSpellingInputLength = 64;

class SpellingJudgement {
  const SpellingJudgement({
    required this.correct,
    required this.nearMiss,
    required this.distance,
  });

  final bool correct;

  /// 「只差几个字母」：正确但需要提示，并按 q=3 记。
  final bool nearMiss;

  /// 编辑距离；输入过长或完全一致时无意义，分别记为 -1 / 0。
  final int distance;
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

/// 容错档位：≤4 个字母必须精确；5~7 容 1 个；≥8 容 2 个。
int allowedTyposFor(int length) {
  if (length <= 4) return 0;
  if (length <= 7) return 1;
  return 2;
}

/// Damerau-Levenshtein：把相邻字母写反（teh → the）只算 1 次编辑。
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

SpellingJudgement judgeSpelling({
  required String expected,
  required String input,
}) {
  final target = normalizeSpelling(expected);
  final actual = normalizeSpelling(input);
  if (actual.isEmpty) {
    return const SpellingJudgement(correct: false, nearMiss: false, distance: 0);
  }
  if (actual == target) {
    return const SpellingJudgement(correct: true, nearMiss: false, distance: 0);
  }
  if (actual.length > maxSpellingInputLength) {
    return const SpellingJudgement(correct: false, nearMiss: false, distance: -1);
  }
  final distance = damerauDistance(target, actual);
  if (distance <= allowedTyposFor(target.length)) {
    return SpellingJudgement(correct: true, nearMiss: true, distance: distance);
  }
  return SpellingJudgement(correct: false, nearMiss: false, distance: distance);
}

int _min3(int a, int b, int c) {
  final ab = a < b ? a : b;
  return ab < c ? ab : c;
}
