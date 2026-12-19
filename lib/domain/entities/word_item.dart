import 'word_definition.dart';

/// 记忆状态机。
/// new -> learning -> review -> mastered
///         ^ 答错（q<3）时回到 learning，并把 repetitions 归零
enum WordStatus {
  newWord('new'),
  learning('learning'),
  review('review'),
  mastered('mastered'),
  suspended('suspended');

  const WordStatus(this.dbValue);

  final String dbValue;

  static WordStatus fromDb(String value) => switch (value) {
        'learning' => WordStatus.learning,
        'review' => WordStatus.review,
        'mastered' => WordStatus.mastered,
        'suspended' => WordStatus.suspended,
        _ => WordStatus.newWord,
      };
}

/// AI 掌握度等级（产品口径：未学 / 眼熟 / 认识 / 会用）。
enum MasteryLevel {
  unseen('unseen', '未学'),
  familiar('familiar', '眼熟'),
  known('known', '认识'),
  productive('productive', '会用');

  const MasteryLevel(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static MasteryLevel? fromDb(String? value) => switch (value) {
        'unseen' => MasteryLevel.unseen,
        'familiar' => MasteryLevel.familiar,
        'known' => MasteryLevel.known,
        'productive' => MasteryLevel.productive,
        _ => null,
      };

  static MasteryLevel fromScore(int score) => switch (score) {
        >= 80 => MasteryLevel.productive,
        >= 60 => MasteryLevel.known,
        >= 40 => MasteryLevel.familiar,
        _ => MasteryLevel.unseen,
      };
}

/// SM-2 的全部可变状态。单独建模，方便纯函数测试与迁移映射。
class SchedulingState {
  const SchedulingState({
    this.status = WordStatus.newWord,
    this.easeFactor = 2.5,
    this.intervalDays = 0,
    this.repetitions = 0,
    this.lapses = 0,
    this.nextReviewAt,
    this.lastReviewAt,
  });

  final WordStatus status;
  final double easeFactor;
  final int intervalDays;
  final int repetitions;
  final int lapses;
  final DateTime? nextReviewAt;
  final DateTime? lastReviewAt;

  bool isDue(DateTime now) => nextReviewAt != null && !nextReviewAt!.isAfter(now);

  SchedulingState copyWith({
    WordStatus? status,
    double? easeFactor,
    int? intervalDays,
    int? repetitions,
    int? lapses,
    DateTime? nextReviewAt,
    DateTime? lastReviewAt,
    bool clearNextReviewAt = false,
  }) {
    return SchedulingState(
      status: status ?? this.status,
      easeFactor: easeFactor ?? this.easeFactor,
      intervalDays: intervalDays ?? this.intervalDays,
      repetitions: repetitions ?? this.repetitions,
      lapses: lapses ?? this.lapses,
      nextReviewAt: clearNextReviewAt ? null : (nextReviewAt ?? this.nextReviewAt),
      lastReviewAt: lastReviewAt ?? this.lastReviewAt,
    );
  }
}

class WordItem {
  WordItem({
    required this.id,
    required this.wordBookId,
    required this.word,
    required this.wordKey,
    this.position = 0,
    this.unitIndex = 0,
    this.unitTitle,
    this.sectionIndex = 0,
    this.sectionTitle,
    this.phonetic,
    this.extend,
    this.note,
    this.scheduling = const SchedulingState(),
    this.aiMasteryScore,
    this.aiMasteryLevel,
    this.aiMasteryAt,
    this.userMarkedLevel,
    this.lastReviewCorrect,
    this.wrongAt,
    this.importSessionId,
    this.cutAt,
    this.definitions = const [],
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String wordBookId;
  final String word;
  final String wordKey;

  /// 导入顺序：同一本词书内新词按它升序出词（0 起，追加导入接在最大值之后）。
  final int position;

  /// 导入时按分隔线 / `#` `##` 标题划分的单元与小节，只影响分组展示。
  final int unitIndex;
  final String? unitTitle;
  final int sectionIndex;
  final String? sectionTitle;

  final String? phonetic;

  /// AI 补充的例句/词根/辨析，独立字段，绝不与主释义混写。
  final String? extend;
  final String? note;

  final SchedulingState scheduling;

  /// AI 掌握分（0–100）。只做展示与选词权重，不进入 SM-2 间隔公式。
  final int? aiMasteryScore;
  final MasteryLevel? aiMasteryLevel;
  final DateTime? aiMasteryAt;

  /// 用户手动标记优先级最高，会屏蔽 AI 掌握分对选词的影响。
  final MasteryLevel? userMarkedLevel;

  /// 最近一次作答是否正确（null=未作答）。P0 错词本归集依据：=0 且未清除。
  final bool? lastReviewCorrect;

  /// 最近一次答错时间；答对后清空。用于错词排序与「次日重练」。
  final DateTime? wrongAt;

  final String? importSessionId;

  /// 0.12 斩词时间：非空表示「斩掉（不再出现）」。
  /// 只影响新词 / 复习 / 错词队列，不删词条、不改任何历史与调度字段。
  final DateTime? cutAt;

  final List<WordDefinition> definitions;

  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  bool get isDeleted => deletedAt != null;

  bool get isCut => cutAt != null;

  bool get hasUserDefinition =>
      definitions.any((d) => d.source == DefinitionSource.userImport && d.deletedAt == null);

  /// 展示顺序：用户释义 → 本地词库 → AI；同来源按 position。
  List<WordDefinition> get sortedDefinitions {
    final list = definitions.where((d) => d.deletedAt == null).toList()
      ..sort((a, b) {
        final bySource = a.source.displayPriority.compareTo(b.source.displayPriority);
        if (bySource != 0) return bySource;
        final byPosition = a.position.compareTo(b.position);
        if (byPosition != 0) return byPosition;
        return a.createdAt.compareTo(b.createdAt);
      });
    return list;
  }

  /// 主释义：排序后的第一条。列表页、选择题干都用它。
  WordDefinition? get primaryDefinition {
    final list = sortedDefinitions;
    return list.isEmpty ? null : list.first;
  }

  /// 除主释义外的「补充释义」，界面上不加粗、排在下方。
  List<WordDefinition> get supplementaryDefinitions {
    final list = sortedDefinitions;
    return list.length <= 1 ? const [] : list.sublist(1);
  }

  WordItem copyWith({
    String? phonetic,
    String? extend,
    String? note,
    SchedulingState? scheduling,
    int? aiMasteryScore,
    MasteryLevel? aiMasteryLevel,
    DateTime? aiMasteryAt,
    MasteryLevel? userMarkedLevel,
    bool? lastReviewCorrect,
    DateTime? wrongAt,
    bool clearWrongAt = false,
    DateTime? cutAt,
    bool clearCutAt = false,
    List<WordDefinition>? definitions,
    DateTime? updatedAt,
  }) {
    return WordItem(
      id: id,
      wordBookId: wordBookId,
      word: word,
      wordKey: wordKey,
      position: position,
      unitIndex: unitIndex,
      unitTitle: unitTitle,
      sectionIndex: sectionIndex,
      sectionTitle: sectionTitle,
      phonetic: phonetic ?? this.phonetic,
      extend: extend ?? this.extend,
      note: note ?? this.note,
      scheduling: scheduling ?? this.scheduling,
      aiMasteryScore: aiMasteryScore ?? this.aiMasteryScore,
      aiMasteryLevel: aiMasteryLevel ?? this.aiMasteryLevel,
      aiMasteryAt: aiMasteryAt ?? this.aiMasteryAt,
      userMarkedLevel: userMarkedLevel ?? this.userMarkedLevel,
      lastReviewCorrect: lastReviewCorrect ?? this.lastReviewCorrect,
      wrongAt: clearWrongAt ? null : (wrongAt ?? this.wrongAt),
      importSessionId: importSessionId,
      cutAt: clearCutAt ? null : (cutAt ?? this.cutAt),
      definitions: definitions ?? this.definitions,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt,
    );
  }
}
