import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/srs/ai_weight.dart';

void main() {
  final now = DateTime(2026, 12, 16, 9);

  test('权重范围 1.0 ~ 1.5', () {
    expect(
      aiSelectionWeight(AiMasteryHint(score: 100, updatedAt: now), now: now),
      closeTo(1.0, 1e-9),
    );
    expect(
      aiSelectionWeight(AiMasteryHint(score: 0, updatedAt: now), now: now),
      closeTo(1.5, 1e-9),
    );
    expect(
      aiSelectionWeight(AiMasteryHint(score: 60, updatedAt: now), now: now),
      closeTo(1.2, 1e-9),
    );
  });

  test('用户申诉或过期分数不影响选词', () {
    expect(
      aiSelectionWeight(
        AiMasteryHint(score: 0, updatedAt: now, userOverridden: true),
        now: now,
      ),
      1.0,
    );
    expect(
      aiSelectionWeight(
        AiMasteryHint(score: 0, updatedAt: now.subtract(const Duration(days: 30))),
        now: now,
      ),
      1.0,
    );
    expect(aiSelectionWeight(null, now: now), 1.0);
  });

  test('加权抽样倾向低分单词，且不重复', () {
    final low = List.generate(100, (i) => 'low_$i');
    final high = List.generate(100, (i) => 'high_$i');
    final all = [...low, ...high];
    final picked = weightedSampleWithoutReplacement(
      items: all,
      weightOf: (word) => word.startsWith('low') ? 1.5 : 1.0,
      size: 100,
      random: Random(7),
    );

    expect(picked.length, 100);
    expect(picked.toSet().length, 100);
    final lowCount = picked.where((w) => w.startsWith('low')).length;
    expect(lowCount, greaterThan(50));
  });

  test('size 超过候选数时返回全部', () {
    final picked = weightedSampleWithoutReplacement(
      items: ['a', 'b'],
      weightOf: (_) => 1.0,
      size: 10,
      random: Random(1),
    );
    expect(picked.toSet(), {'a', 'b'});
  });
}
