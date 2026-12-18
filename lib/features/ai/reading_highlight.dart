import 'package:material_ui/material_ui.dart';

/// 证据句高亮：把 passage 拆成「普通文本 + 证据句」的 span 列表。
///
/// 纯函数，便于单测；找不到证据时整段按普通文本返回。
List<TextSpan> highlightEvidenceSpans(
  String passage,
  String evidence, {
  TextStyle? normalStyle,
  required TextStyle highlightStyle,
}) {
  final target = evidence.trim();
  if (target.isEmpty) {
    return [TextSpan(text: passage, style: normalStyle)];
  }
  final index = passage.indexOf(target);
  if (index < 0) {
    return [TextSpan(text: passage, style: normalStyle)];
  }
  final spans = <TextSpan>[];
  if (index > 0) {
    spans.add(TextSpan(text: passage.substring(0, index), style: normalStyle));
  }
  spans.add(TextSpan(text: target, style: highlightStyle));
  final tail = index + target.length;
  if (tail < passage.length) {
    spans.add(TextSpan(text: passage.substring(tail), style: normalStyle));
  }
  return spans;
}

/// 找包含指定词（含常见词形变化）的第一句原文，用于「给定词回看」。
String sentenceContaining(String passage, String word) {
  final base = word.trim().toLowerCase();
  if (base.isEmpty) return '';
  for (final sentence in _splitSentences(passage)) {
    final lower = sentence.toLowerCase();
    if (lower.contains(base) ||
        lower.contains('${base}s') ||
        lower.contains('${base}ed') ||
        lower.contains('${base}ing') ||
        lower.contains('${base}d')) {
      return sentence;
    }
  }
  return '';
}

List<String> _splitSentences(String passage) {
  final result = <String>[];
  var start = 0;
  for (var i = 0; i < passage.length; i++) {
    final char = passage[i];
    if (char == '.' || char == '!' || char == '?') {
      final sentence = passage.substring(start, i + 1).trim();
      if (sentence.isNotEmpty) result.add(sentence);
      start = i + 1;
    }
  }
  if (start < passage.length) {
    final tail = passage.substring(start).trim();
    if (tail.isNotEmpty) result.add(tail);
  }
  return result;
}
