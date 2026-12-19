import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/study/vocab_estimate.dart';

VocabBandStat _stat(
  VocabBand band, {
  required int population,
  required int known,
  required int unsure,
  required int answered,
}) {
  return VocabBandStat(
    band: band,
    population: population,
    answered: answered,
    known: known,
    unsure: unsure,
  );
}

void main() {
  test('全认识：估算接近词库总词数，区间 ±10%', () {
    final stats = [
      for (final band in vocabBands)
        _stat(band, population: 5000, known: 5, unsure: 0, answered: 5),
    ];
    final estimate = estimateVocabulary(stats);
    expect(estimate.point, 30000);
    expect(estimate.low, 27000);
    expect(estimate.high, 33000);
    expect(estimate.known, 30);
    expect(estimate.unsure, 0);
    expect(estimate.unknown, 0);
  });

  test('不确定按半分计：一半认识一半不确定 = 75%', () {
    final stats = [
      _stat(
        vocabBands.first,
        population: 1000,
        known: 2,
        unsure: 2,
        answered: 5,
      ),
      for (final band in vocabBands.skip(1))
        _stat(band, population: 0, known: 0, unsure: 0, answered: 0),
    ];
    final estimate = estimateVocabulary(stats);
    expect(estimate.point, 600); // (2 + 2*0.5) / 5 * 1000
    expect(estimate.low, 500);
    expect(estimate.high, 700);
  });

  test('全不认识：估算为 0，区间至少 200', () {
    final stats = [
      for (final band in vocabBands)
        _stat(band, population: 1000, known: 0, unsure: 0, answered: 5),
    ];
    final estimate = estimateVocabulary(stats);
    expect(estimate.point, 0);
    expect(estimate.low, 0);
    expect(estimate.high, 200);
    expect(estimate.unknown, 30);
  });

  test('区间标签带千分位', () {
    const estimate = VocabEstimate(
      low: 4200,
      high: 5100,
      point: 4650,
      known: 20,
      unsure: 5,
      unknown: 5,
      bands: [],
    );
    expect(estimate.rangeLabel, '4,200–5,100');
  });

  test('词库为空时不会除零，结果保持为 0', () {
    final stats = [
      for (final band in vocabBands)
        _stat(band, population: 0, known: 0, unsure: 0, answered: 0),
    ];
    final estimate = estimateVocabulary(stats);
    expect(estimate.point, 0);
    expect(estimate.high, 200);
  });
}
