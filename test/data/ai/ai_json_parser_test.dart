import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/data/ai/ai_json_parser.dart';

void main() {
  const parser = AiJsonParser();

  test('纯 JSON 数组', () {
    final result = parser.extract(
      '[{"type":"choice","question":"q","answer":"a"}]',
    );
    expect(result.isSuccess, isTrue);
    expect(result.value, isA<List<Object?>>());
  });

  test('Markdown 围栏', () {
    final result = parser.extract('```json\n[{"word":"abandon"}]\n```');
    expect(result.isSuccess, isTrue);
    expect((result.value as List).length, 1);
  });

  test('前后有寒暄，抽取 JSON 片段', () {
    final result = parser.extract('好的，以下是题目：\n[{"a":1}]\n希望有帮助。');
    expect(result.isSuccess, isTrue);
    expect((result.value as List).first, {'a': 1});
  });

  test('行尾多余逗号可修复', () {
    final result = parser.extract('[{"a":1,},]');
    expect(result.isSuccess, isTrue);
    expect(result.repaired, isTrue);
  });

  test('字符串内的括号与逗号不会误判', () {
    final result = parser.extract('[{"q":"a ], b", "a":"x,}"}]');
    expect(result.isSuccess, isTrue);
    expect((result.value as List).first['q'], 'a ], b');
  });

  test('被截断的 JSON 返回错误并保留原文', () {
    final result = parser.extract('[{"a":1},{"b":');
    expect(result.isSuccess, isFalse);
    expect(result.error, contains('截断'));
    expect(result.raw, contains('{"b"'));
  });

  test('完全没有 JSON 时明确报错', () {
    final result = parser.extract('抱歉，我无法完成该请求。');
    expect(result.isSuccess, isFalse);
    expect(result.error, contains('找不到'));
  });
}
