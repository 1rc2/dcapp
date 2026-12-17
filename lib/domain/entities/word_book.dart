import 'word_item.dart';

/// 词书在计划中的状态。
///
/// 官方词书移出计划只改状态，词条与 SM-2 / 错词 / 统计记录全部保留；
/// 重新加入时直接复用同一本 user_book，进度接着走。
enum BookState {
  active('active'),
  removed('removed');

  const BookState(this.dbValue);

  final String dbValue;

  static BookState fromDb(String? value) => value == 'removed' ? BookState.removed : BookState.active;
}

class WordBook {
  WordBook({
    required this.id,
    required this.name,
    this.description,
    this.sourceBookId,
    this.dailyNewLimit = 20,
    this.sortOrder = 0,
    this.state = BookState.active,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.items = const [],
  });

  final String id;
  final String name;
  final String? description;

  /// 官方词书模板 id（dict 资产里的 official_book.id）；NULL 表示用户自建/导入。
  final String? sourceBookId;

  final int dailyNewLimit;
  final int sortOrder;
  final BookState state;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  /// 仅在聚合查询时填充；列表页默认不加载，避免一次拉 1 万词。
  final List<WordItem> items;

  bool get isDeleted => deletedAt != null;

  /// 官方词书加入计划后只读：不能改名、不能删词、不能追加导入。
  bool get isOfficial => sourceBookId != null;

  bool get isRemoved => state == BookState.removed;

  WordBook copyWith({
    String? name,
    String? description,
    String? sourceBookId,
    int? dailyNewLimit,
    int? sortOrder,
    BookState? state,
    DateTime? updatedAt,
    DateTime? deletedAt,
  }) {
    return WordBook(
      id: id,
      name: name ?? this.name,
      description: description ?? this.description,
      sourceBookId: sourceBookId ?? this.sourceBookId,
      dailyNewLimit: dailyNewLimit ?? this.dailyNewLimit,
      sortOrder: sortOrder ?? this.sortOrder,
      state: state ?? this.state,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
    );
  }
}
