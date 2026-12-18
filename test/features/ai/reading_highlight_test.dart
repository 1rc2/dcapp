import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wordbook/features/ai/reading_highlight.dart';

void main() {
  test('证据句被单独高亮，且拼回原文不丢字', () {
    const passage =
        'The first sentence mentions apple. The second sentence mentions brave.';
    const evidence = 'The second sentence mentions brave.';
    final spans = highlightEvidenceSpans(
      passage,
      evidence,
      highlightStyle: const TextStyle(backgroundColor: Color(0xFFFFF1A8)),
    );

    expect(spans.length, 2);
    expect(spans.map((span) => span.text).join(), passage);
    final highlighted = spans.where(
      (span) => span.style?.backgroundColor != null,
    );
    expect(highlighted, hasLength(1));
    expect(highlighted.first.text, evidence);
  });

  test('证据句不在原文时整段普通展示，不抛错', () {
    final spans = highlightEvidenceSpans(
      'short passage.',
      'not here',
      highlightStyle: const TextStyle(backgroundColor: Color(0xFFFFF1A8)),
    );
    expect(spans.length, 1);
    expect(spans.first.style?.backgroundColor, isNull);
  });

  test('给定词回看能找到包含词形变化的句子', () {
    const passage = 'Apples are sweet. Brave dogs run fast.';
    expect(sentenceContaining(passage, 'apple'), 'Apples are sweet.');
    expect(sentenceContaining(passage, 'brave'), 'Brave dogs run fast.');
    expect(sentenceContaining(passage, 'candle'), isEmpty);
  });
}
