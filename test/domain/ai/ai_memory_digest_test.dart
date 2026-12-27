import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/ai/ai_memory.dart';

AiMemoryItem _item({
  required AiMemoryKind kind,
  required String key,
  required String title,
  required String content,
  required int weight,
  int minute = 0,
}) {
  final at = DateTime(2026, 12, 26, 12, minute);
  return AiMemoryItem(
    id: key,
    kind: kind,
    memoryKey: key,
    title: title,
    content: content,
    weight: weight,
    source: 'local_stats',
    createdAt: at,
    updatedAt: at,
  );
}

void main() {
  test('空记忆不注入：摘要为空字符串', () {
    final digest = MemoryDigestBuilder.build(const []);
    expect(digest.isEmpty, isTrue);
    expect(digest.text, '');
  });

  test('按重要度注入并在预算处截断，绝不超长', () {
    final items = [
      _item(
        kind: AiMemoryKind.weakWord,
        key: 'word:1',
        title: '低频薄弱词',
        content: '错误 1 次 / 共 2 次',
        weight: 50,
      ),
      _item(
        kind: AiMemoryKind.preference,
        key: 'pref',
        title: '学习偏好',
        content: '每日新词合计 20 个；题型：拼写、看词选义',
        weight: 90,
      ),
      _item(
        kind: AiMemoryKind.dailySummary,
        key: 'daily:1',
        title: '12-25 学习',
        content: '30 次作答，新词 20 个，正确率 80%',
        weight: 70,
        minute: 1,
      ),
      _item(
        kind: AiMemoryKind.suggestion,
        key: 'sugg:1',
        title: '12-24 建议',
        content: '每天 15 个新词，先清复习再学新词。',
        weight: 80,
        minute: 2,
      ),
    ];
    final digest = MemoryDigestBuilder.build(items, maxChars: 130);

    expect(digest.length, lessThanOrEqualTo(130));
    expect(digest.text, startsWith(MemoryDigestBuilder.header));
    expect(digest.text, contains('学习偏好'));
    expect(digest.truncated, isTrue);
    // 排序：偏好（90）→ 建议（80）→ 近日（70）→ 薄弱词（50），预算不够先丢低优先级。
    final preferenceIndex = digest.text.indexOf('学习偏好');
    final wordIndex = digest.text.indexOf('低频薄弱词');
    expect(preferenceIndex, greaterThanOrEqualTo(0));
    expect(wordIndex, -1);
    expect(digest.itemCount, lessThan(items.length));
  });

  test('单条正文有上限：超长内容被截短，不会挤占整段预算', () {
    final digest = MemoryDigestBuilder.build(
      [
        _item(
          kind: AiMemoryKind.dailySummary,
          key: 'daily:long',
          title: '12-26 学习',
          content: '很长的学习摘要' * 60,
          weight: 70,
        ),
      ],
      maxChars: 600,
    );
    expect(digest.length, lessThanOrEqualTo(600));
    expect(digest.text, contains('…'));
    expect(digest.text, contains('12-26 学习'));
    // 头部 + 一条被截短的行 + 脚注，仍在预算内。
    expect(digest.itemCount, 1);
  });

  test('极小预算也能保证不超长', () {
    final digest = MemoryDigestBuilder.build(
      [
        _item(
          kind: AiMemoryKind.preference,
          key: 'pref',
          title: '学习偏好',
          content: '每日新词 20 个',
          weight: 90,
        ),
      ],
      maxChars: 20,
    );
    expect(digest.length, lessThanOrEqualTo(20));
    expect(digest.truncated, isTrue);
  });
}
