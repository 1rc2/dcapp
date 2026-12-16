import '../../core/text/word_normalizer.dart';

/// 释义来源。与数据库字段一一对应，是「加粗展示」的唯一依据。
enum DefinitionSource {
  userImport('user_import'),
  localDict('local_dict'),
  ai('ai');

  const DefinitionSource(this.dbValue);

  final String dbValue;

  static DefinitionSource fromDb(String value) => switch (value) {
        'local_dict' => DefinitionSource.localDict,
        'ai' => DefinitionSource.ai,
        _ => DefinitionSource.userImport,
      };

  /// 数字越小越靠前。用户释义永远在主位。
  int get displayPriority => switch (this) {
        DefinitionSource.userImport => 0,
        DefinitionSource.localDict => 1,
        DefinitionSource.ai => 2,
      };

  /// 加粗策略的计算入口，供 UI 与测试共用。
  bool isBold(BoldMode mode) => switch (mode) {
        BoldMode.source => this == DefinitionSource.userImport,
        BoldMode.invert => this != DefinitionSource.userImport,
        BoldMode.off => false,
      };
}

/// 设置项 definition.bold_mode 的取值。
enum BoldMode {
  source('source'),
  invert('invert'),
  off('off');

  const BoldMode(this.dbValue);

  final String dbValue;

  static BoldMode fromDb(String value) => switch (value) {
        'invert' => BoldMode.invert,
        'off' => BoldMode.off,
        _ => BoldMode.source,
      };
}

class WordDefinition {
  WordDefinition({
    required this.id,
    required this.wordItemId,
    required this.text,
    required this.source,
    required this.position,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String wordItemId;
  final String text;
  final DefinitionSource source;
  final int position;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  String get textKey => normalizeDefinitionKey(text);

  WordDefinition copyWith({
    String? text,
    DefinitionSource? source,
    int? position,
    DateTime? updatedAt,
  }) {
    return WordDefinition(
      id: id,
      wordItemId: wordItemId,
      text: text ?? this.text,
      source: source ?? this.source,
      position: position ?? this.position,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt,
    );
  }
}
