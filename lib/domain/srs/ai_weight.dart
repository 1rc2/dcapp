import 'dart:math' as math;

/// AI 掌握分对「选词」的影响参数。
///
/// 明确边界：AI 掌握分 **不进入** SM-2 的间隔/EF 公式，只影响今天先练哪些词。
/// 原因与替代方案见 05 文档。
class AiMasteryHint {
  const AiMasteryHint({
    required this.score,
    required this.updatedAt,
    this.userOverridden = false,
  });

  /// 0..100
  final int score;
  final DateTime updatedAt;

  /// 用户申诉/手动标记后，AI 分不再参与选词。
  final bool userOverridden;
}

class AiWeightConfig {
  const AiWeightConfig({
    this.beta = 0.5,
    this.maxAge = const Duration(days: 14),
  });

  /// beta=0.5 时，score=0 的权重为 1.5，score=100 的权重为 1.0。
  final double beta;

  /// 掌握分超过这个天数就不再影响选词，避免用一次旧测验长期带偏队列。
  final Duration maxAge;
}

/// 选词权重：1.0 ~ 1 + beta。
double aiSelectionWeight(
  AiMasteryHint? hint, {
  required DateTime now,
  AiWeightConfig config = const AiWeightConfig(),
}) {
  if (hint == null || hint.userOverridden) return 1.0;
  if (now.difference(hint.updatedAt) > config.maxAge) return 1.0;
  final score = hint.score.clamp(0, 100);
  final weakness = (100 - score) / 100.0;
  return 1.0 + config.beta * weakness;
}

/// 加权无放回抽样（Efraimidis–Spirakis）。
///
/// 复杂度 O(n log n)，1 万词量级完全够用；给定随机种子时结果可复现，便于单测。
List<T> weightedSampleWithoutReplacement<T>({
  required List<T> items,
  required double Function(T item) weightOf,
  required int size,
  required math.Random random,
}) {
  if (size <= 0 || items.isEmpty) return const [];
  final keyed = <({T item, double key})>[];
  for (final item in items) {
    final weight = weightOf(item);
    if (weight <= 0) continue;
    final u = 1.0 - random.nextDouble(); // (0, 1]
    keyed.add((item: item, key: -math.log(u) / weight));
  }
  keyed.sort((a, b) => a.key.compareTo(b.key));
  return keyed.take(math.min(size, keyed.length)).map((e) => e.item).toList();
}
