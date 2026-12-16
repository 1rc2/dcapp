import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/core/text/word_normalizer.dart' as norm;

void main() {
  test('全角字母转半角，中文标点保持原样', () {
    expect(norm.toHalfWidth('ａｂａｎｄｏｎ'), 'abandon');
    expect(norm.toHalfWidth('ｖ．放弃'), 'v.放弃');
    expect(norm.toHalfWidth('放弃；抛弃，真的？'), '放弃；抛弃，真的？');
    expect(norm.toHalfWidth('（测试）！'), '（测试）！');
  });

  test('零宽字符与 BOM 被移除，空白合并并 trim', () {
    expect(norm.stripInvisible('\uFEFFab\u200Bandon\u200D'), 'abandon');
    expect(norm.collapseWhitespace('  take   off  '), 'take off');
    expect(norm.normalizeWordDisplay(' ａｂａｎｄｏｎ\u200B '), 'abandon');
  });

  test('检索键小写，展示词形保留大小写', () {
    expect(norm.normalizeWordKey('Abandon'), 'abandon');
    expect(norm.normalizeWordDisplay('Abandon'), 'Abandon');
    expect(norm.normalizeDefinitionKey('  V.  放弃 '), 'v. 放弃');
  });

  test('合法性：短语/连字符/撇号/重音字母可通过，脏数据被拦截', () {
    expect(norm.isPlausibleWord('take off'), isTrue);
    expect(norm.isPlausibleWord("don't"), isTrue);
    expect(norm.isPlausibleWord('well-known'), isTrue);
    expect(norm.isPlausibleWord('café'), isTrue);
    expect(norm.isPlausibleWord(''), isFalse);
    expect(norm.isPlausibleWord('12345'), isFalse);
    expect(norm.isPlausibleWord('a' * 65), isFalse);
    expect(norm.isPlausibleWord('bad\u0000word'), isFalse);
  });
}
