import 'dart:convert';

/// 大模型返回 JSON 的抽取结果。
///
/// 现实情况：即使要求「只输出 JSON」，模型仍会加 ```json 围栏、前后寒暄、
/// 行尾多余逗号，或者被 max_tokens 截断。这里做的是「尽量抽出来」，
/// 抽不出来就把原文交还给 UI（查看原始返回 / 手动整理），绝不静默丢数据。
class JsonExtractionResult {
  const JsonExtractionResult({
    this.value,
    this.error,
    required this.raw,
    this.repaired = false,
  });

  final Object? value;
  final String? error;
  final String raw;
  final bool repaired;

  bool get isSuccess => error == null && value != null;
}

class AiJsonParser {
  const AiJsonParser();

  JsonExtractionResult extract(String content) {
    final raw = content;
    var text = content.trim();
    if (text.isEmpty) {
      return JsonExtractionResult(raw: raw, error: '模型返回为空。');
    }

    text = _stripCodeFence(text);

    final direct = _tryDecode(text);
    if (direct != null) {
      return JsonExtractionResult(value: direct, raw: raw);
    }

    final candidate = _findFirstJsonSpan(text);
    if (candidate == null) {
      final hasStart = text.contains('{') || text.contains('[');
      return JsonExtractionResult(
        raw: raw,
        error: hasStart ? 'JSON 不完整：括号未闭合，可能被截断。' : '返回文本中找不到 JSON 起始符（{ 或 [）。',
      );
    }

    final parsed = _tryDecode(candidate);
    if (parsed != null) {
      return JsonExtractionResult(
        value: parsed,
        raw: raw,
        repaired: text != raw.trim(),
      );
    }

    final sanitized = _stripTrailingCommas(candidate);
    final parsedAgain = _tryDecode(sanitized);
    if (parsedAgain != null) {
      return JsonExtractionResult(value: parsedAgain, raw: raw, repaired: true);
    }

    return JsonExtractionResult(
      raw: raw,
      error: candidate.length < text.length
          ? 'JSON 可能被截断或不完整（长度 ${candidate.length}）。'
          : 'JSON 语法无法解析。',
    );
  }

  static String _stripCodeFence(String text) {
    if (!text.startsWith('```')) return text;
    final firstNewline = text.indexOf('\n');
    if (firstNewline < 0) return text;
    var body = text.substring(firstNewline + 1);
    final closing = body.lastIndexOf('```');
    if (closing >= 0) {
      body = body.substring(0, closing);
    }
    return body.trim();
  }

  static Object? _tryDecode(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  /// 从第一个 `{` / `[` 开始，做字符串感知的括号配对，截出完整 JSON 片段。
  static String? _findFirstJsonSpan(String text) {
    var start = -1;
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (ch == '{' || ch == '[') {
        start = i;
        break;
      }
    }
    if (start < 0) return null;

    final end = _findBalancedEnd(text, start);
    if (end == null) return null;
    return text.substring(start, end + 1);
  }

  static int? _findBalancedEnd(String text, int start) {
    final open = text[start];
    final close = open == '{' ? '}' : ']';
    var depth = 0;
    var inString = false;
    var escaped = false;

    for (var i = start; i < text.length; i++) {
      final ch = text[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == '\\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }
      if (ch == '"') {
        inString = true;
      } else if (ch == open) {
        depth++;
      } else if (ch == close) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return null;
  }

  /// 去掉 `,]` / `,}` 这类行尾逗号，不触碰字符串内部。
  static String _stripTrailingCommas(String text) {
    final buffer = StringBuffer();
    var inString = false;
    var escaped = false;
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inString) {
        buffer.write(ch);
        if (escaped) {
          escaped = false;
        } else if (ch == '\\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }
      if (ch == '"') {
        inString = true;
        buffer.write(ch);
        continue;
      }
      if (ch == ',') {
        var j = i + 1;
        while (j < text.length &&
            (text[j] == ' ' ||
                text[j] == '\n' ||
                text[j] == '\r' ||
                text[j] == '\t')) {
          j++;
        }
        if (j < text.length && (text[j] == ']' || text[j] == '}')) {
          continue;
        }
      }
      buffer.write(ch);
    }
    return buffer.toString();
  }
}
