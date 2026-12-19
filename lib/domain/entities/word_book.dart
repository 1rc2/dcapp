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
    this.edition = 'full',
    this.dailyNewLimit = 20,
    this.dailyReviewLimit = 60,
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

  /// 0.12 官方词书分层：`full` 完整版 / `core` 核心版。
  /// 两版各自是一本独立 user_book，进度、错词、统计完全独立。
  final String edition;

  final int dailyNewLimit;

  /// 每日复习上限：到量后当天不再推复习，避免休假回来一次面对几百个词。
  final int dailyReviewLimit;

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

  bool get isCoreEdition => edition == 'core';

  bool get isRemoved => state == BookState.removed;

  WordBook copyWith({
    String? name,
    String? description,
    String? sourceBookId,
    String? edition,
    int? dailyNewLimit,
    int? dailyReviewLimit,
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
      edition: edition ?? this.edition,
      dailyNewLimit: dailyNewLimit ?? this.dailyNewLimit,
      dailyReviewLimit: dailyReviewLimit ?? this.dailyReviewLimit,
      sortOrder: sortOrder ?? this.sortOrder,
      state: state ?? this.state,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
    );
  }
}
