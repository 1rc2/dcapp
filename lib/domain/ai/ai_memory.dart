/// 本地记忆区的数据结构与「有界摘要」构建。
///
/// 记忆不是原始聊天记录堆叠：每条都是结构化事实（学习摘要、薄弱项、偏好、
/// 历史建议、用户反馈），按 key 幂等更新。注入 AI 时只取排序后的一段，
/// 硬性限制字符数，保证长期使用不会把提示词撑爆、也不会因为对话变长丢关键信息。
library;

enum AiMemoryKind {
  dailySummary('daily_summary', '近日学习'),
  weakWord('weak_word', '薄弱单词'),
  weakType('weak_type', '薄弱题型'),
  preference('preference', '学习偏好'),
  suggestion('suggestion', '历史建议'),
  feedback('feedback', '用户反馈');

  const AiMemoryKind(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static AiMemoryKind? fromDb(String value) {
    for (final kind in AiMemoryKind.values) {
      if (kind.dbValue == value) return kind;
    }
    return null;
  }
}

class AiMemoryItem {
  const AiMemoryItem({
    required this.id,
    required this.kind,
    required this.memoryKey,
    required this.title,
    required this.content,
    required this.weight,
    required this.source,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final AiMemoryKind kind;

  /// 幂等键：同一 kind 下相同 key 只保留一条（如 `daily:2026-12-26`）。
  final String memoryKey;
  final String title;
  final String content;

  /// 越大越优先注入（反馈 > 偏好 > 建议 > 近日 > 题型 > 单词）。
  final int weight;
  final String source;
  final DateTime createdAt;
  final DateTime updatedAt;
}

/// 待写入的记忆（仓储负责按 [memoryKey] 幂等 upsert）。
class AiMemoryDraft {
  const AiMemoryDraft({
    required this.kind,
    required this.memoryKey,
    required this.title,
    required this.content,
    required this.weight,
    required this.source,
  });

  final AiMemoryKind kind;
  final String memoryKey;
  final String title;
  final String content;
  final int weight;
  final String source;
}

/// 注入提示词的有界摘要。
class MemoryDigest {
  const MemoryDigest({
    required this.text,
    this.itemCount = 0,
    this.truncated = false,
  });

  static const MemoryDigest empty = MemoryDigest(text: '');

  final String text;
  final int itemCount;
  final bool truncated;

  bool get isEmpty => text.trim().isEmpty;
  int get length => text.length;
}

/// 摘要构建：按重要度排序、逐行塞入、超限即停。
class MemoryDigestBuilder {
  const MemoryDigestBuilder._();

  /// 默认上限 600 字符（约 450 token），随每条请求发送。
  static const int defaultMaxChars = 600;

  static const String header = '【本地学习记忆（摘要，仅供背景参考）】';
  static const String footer = '（以上为本地摘录：不要逐条复述，也不要编造未提供的数据。）';

  /// 每条记忆的正文上限，避免单条挤占全部预算。
  static const int maxContentChars = 120;

  static MemoryDigest build(
    List<AiMemoryItem> items, {
    int maxChars = defaultMaxChars,
  }) {
    if (items.isEmpty) return MemoryDigest.empty;
    final sorted = [...items]
      ..sort((a, b) {
        final byWeight = b.weight.compareTo(a.weight);
        if (byWeight != 0) return byWeight;
        return b.updatedAt.compareTo(a.updatedAt);
      });

    final lines = <String>[];
    var used = header.length + footer.length;
    var truncated = false;
    for (final item in sorted) {
      final content = _shorten(item.content);
      final line = '- ${item.title}：$content';
      if (used + line.length + 1 > maxChars) {
        truncated = true;
        continue;
      }
      lines.add(line);
      used += line.length + 1;
    }

    if (lines.isEmpty) {
      // 预算连一条都放不下：至少给出头部，避免把半句记忆塞进提示词。
      final text = _clip(header, maxChars);
      return MemoryDigest(text: text, itemCount: 0, truncated: true);
    }

    final text = '$header\n${lines.join('\n')}\n$footer';
    return MemoryDigest(
      text: _clip(text, maxChars),
      itemCount: lines.length,
      truncated: truncated || text.length > maxChars,
    );
  }

  static String _shorten(String content) {
    final trimmed = content.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (trimmed.length <= maxContentChars) return trimmed;
    return '${trimmed.substring(0, maxContentChars - 1)}…';
  }

  static String _clip(String text, int maxChars) {
    if (text.length <= maxChars) return text;
    if (maxChars <= 1) return text.substring(0, maxChars);
    return '${text.substring(0, maxChars - 1)}…';
  }
}
