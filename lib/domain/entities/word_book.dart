import 'word_item.dart';

class WordBook {
  WordBook({
    required this.id,
    required this.name,
    this.description,
    this.dailyNewLimit = 20,
    this.sortOrder = 0,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.items = const [],
  });

  final String id;
  final String name;
  final String? description;
  final int dailyNewLimit;
  final int sortOrder;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  /// 仅在聚合查询时填充；列表页默认不加载，避免一次拉 1 万词。
  final List<WordItem> items;

  bool get isDeleted => deletedAt != null;

  WordBook copyWith({
    String? name,
    String? description,
    int? dailyNewLimit,
    int? sortOrder,
    DateTime? updatedAt,
    DateTime? deletedAt,
  }) {
    return WordBook(
      id: id,
      name: name ?? this.name,
      description: description ?? this.description,
      dailyNewLimit: dailyNewLimit ?? this.dailyNewLimit,
      sortOrder: sortOrder ?? this.sortOrder,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
    );
  }
}
