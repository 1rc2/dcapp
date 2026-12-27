import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/study/spelling_judge.dart';

void main() {
  SpellingJudgement judge(String expected, String input) =>
      judgeSpelling(expected: expected, input: input);

  group('完全一致：大小写、首尾空格、多余空格、全角空格、弯引号、连字符都不影响', () {
    test('精确一致可记「认识」', () {
      expect(judge('abandon', 'abandon').exact, isTrue);
      expect(judge('abandon', '  ABANDON  ').exact, isTrue);
      expect(judge('ice cream', 'ice     cream').exact, isTrue);
      expect(judge('ice cream', 'ice　cream').exact, isTrue);
      expect(judge("don't", 'don’t').exact, isTrue);
      expect(judge('well-known', 'well–known').exact, isTrue);
    });
  });

  group('近似正确：只有连字符 / 空格写法差异，判对但只能记「模糊」', () {
    test('ice cream ↔ ice-cream', () {
      final result = judge('ice cream', 'ice-cream');
      expect(result.correct, isTrue);
      expect(result.nearMiss, isTrue);
      expect(result.exact, isFalse);
    });

    test('well-known ↔ well known / wellknown', () {
      expect(judge('well-known', 'well known').nearMiss, isTrue);
      expect(judge('well-known', 'wellknown').nearMiss, isTrue);
      expect(judge('well-known', 'WELL KNOWN').nearMiss, isTrue);
    });

    test('反向：词条本身带空格，用户写成连字符同样近似正确', () {
      final result = judge('ice cream', 'icecream');
      expect(result.correct, isTrue);
      expect(result.nearMiss, isTrue);
    });
  });

  group('判错：少字母 / 字母错序 / 多字母 / 换字母一律算错', () {
    test('少一个字母判错', () {
      final result = judge('abandon', 'abandn');
      expect(result.correct, isFalse);
      expect(result.nearMiss, isFalse);
    });

    test('多一个字母判错', () {
      expect(judge('abandon', 'abanddon').correct, isFalse);
    });

    test('相邻字母错序判错（不再按 Damerau 容错）', () {
      final result = judge('abandon', 'abandno');
      expect(result.correct, isFalse);
      expect(result.distance, 1);
    });

    test('长词也不容 1~2 个错字', () {
      expect(judge('absolute', 'absxlxte').correct, isFalse);
      expect(judge('abandon', 'abxndon').correct, isFalse);
    });

    test('完全不同 / 只有词头相同都判错', () {
      expect(judge('abandon', 'ability').correct, isFalse);
      expect(judge('abandon', 'aband').correct, isFalse);
    });

    test('连字符被替换成字母也算错', () {
      expect(judge('well-known', 'wellknownn').correct, isFalse);
    });
  });

  test('空输入判错，不算近似正确', () {
    final result = judge('abandon', '   ');
    expect(result.correct, isFalse);
    expect(result.nearMiss, isFalse);
    expect(result.distance, -1);
  });

  test('超长粘贴直接判错，不构造大矩阵', () {
    final result = judge('abandon', 'a' * (maxSpellingInputLength + 1));
    expect(result.correct, isFalse);
    expect(result.distance, -1);
  });
}
