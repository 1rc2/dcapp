import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/study/spelling_judge.dart';

void main() {
  SpellingJudgement judge(String expected, String input) =>
      judgeSpelling(expected: expected, input: input);

  test('完全一致：大小写、首尾空格、全角空格、弯引号、连字符都不影响', () {
    expect(judge('abandon', 'abandon').correct, isTrue);
    expect(judge('abandon', ' ABANDON ').correct, isTrue);
    expect(judge('ice cream', 'ice\u00A0\u00A0cream').correct, isTrue);
    expect(judge("don't", 'don’t').correct, isTrue);
    expect(judge('well-known', 'well–known').correct, isTrue);
    expect(judge('abandon', 'abandon').nearMiss, isFalse);
  });

  test('少一个字母：5~7 字母容 1 个，按认识记（nearMiss）', () {
    final result = judge('abandon', 'abandn');
    expect(result.correct, isTrue);
    expect(result.nearMiss, isTrue);
    expect(result.distance, 1);
  });

  test('多一个字母：同样容 1 个', () {
    final result = judge('abandon', 'abanddon');
    expect(result.correct, isTrue);
    expect(result.nearMiss, isTrue);
    expect(result.distance, 1);
  });

  test('相邻字母换位：Damerau 只算 1 次编辑', () {
    final result = judge('abandon', 'abandno');
    expect(result.correct, isTrue);
    expect(result.nearMiss, isTrue);
    expect(result.distance, 1);
  });

  test('≤4 个字母必须精确：猫写成 cta 判错', () {
    final result = judge('cat', 'cta');
    expect(result.correct, isFalse);
    expect(result.distance, 1);
  });

  test('5~7 字母容不下 2 处错误', () {
    expect(judge('study', 'stxdz').correct, isFalse);
  });

  test('≥8 字母容 2 处错误', () {
    final result = judge('absolute', 'absxlxte');
    expect(result.correct, isTrue);
    expect(result.nearMiss, isTrue);
    expect(result.distance, 2);
  });

  test('空输入判错，不算 nearMiss', () {
    final result = judge('abandon', '   ');
    expect(result.correct, isFalse);
    expect(result.nearMiss, isFalse);
  });

  test('超长粘贴直接判错，不构造大矩阵', () {
    final result = judge('abandon', 'a' * (maxSpellingInputLength + 1));
    expect(result.correct, isFalse);
    expect(result.distance, -1);
  });

  test('完全不同的词判错', () {
    expect(judge('abandon', 'ability').correct, isFalse);
  });

  test('容错档位边界：4→0、5→1、7→1、8→2', () {
    expect(allowedTyposFor(4), 0);
    expect(allowedTyposFor(5), 1);
    expect(allowedTyposFor(7), 1);
    expect(allowedTyposFor(8), 2);
  });
}
