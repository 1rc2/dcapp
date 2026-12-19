/// 词书库（官方词书）领域模型与仓储契约。
///
/// 官方词书是只读模板：加入计划后不能改名/删词/改释义，只能调每日新词、
/// 开始学习、导出、移出计划。移出只改状态，进度与错词保留。
library;

import '../entities/word_book.dart';

/// 0.12 官方词书分层：完整版 / 核心版。
///
/// 两版各自落成一本独立 user_book（进度、错词、统计完全独立），
/// 核心版按书内词频取前 30%（至少 500 词），书名带「·核心」。
enum BookEdition {
  full('full', '完整版'),
  core('core', '核心版');

  const BookEdition(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static BookEdition fromDb(String? value) =>
      value == 'core' ? BookEdition.core : BookEdition.full;
}

/// 核心版词量：书内前 30%，至少 500 词，且不超过书本身的词量。
int coreEditionWordCount(int total, {double ratio = 0.3, int minWords = 500}) {
  if (total <= 0) return 0;
  final target = (total * ratio).ceil();
  final size = target < minWords ? minWords : target;
  return size > total ? total : size;
}

/// 是否提供核心版：只针对 ECDICT 考试词书；高频核心书本身不再拆，
/// 用户导入的词表（如《28考研刘晓燕》）也不当官方考试词书拆。
bool supportsCoreEdition({required String id, required String source}) =>
    source.startsWith('ECDICT') && id != 'official_highfreq';

enum OfficialBookStatus {
  notAdded,
  active,
  removed;

  String get label => switch (this) {
        OfficialBookStatus.notAdded => '未添加',
        OfficialBookStatus.active => '已加入计划',
        OfficialBookStatus.removed => '已移除·进度保留',
      };
}

/// 与已加入计划的其他词书的重叠词。
class BookOverlap {
  const BookOverlap({required this.bookName, required this.count});

  final String bookName;
  final int count;
}

class OfficialBookSummary {
  const OfficialBookSummary({
    required this.id,
    required this.title,
    required this.tagRule,
    required this.sortOrder,
    required this.wordCount,
    required this.license,
    required this.source,
    required this.status,
    this.userBookId,
    this.learned = 0,
    this.dueCount = 0,
    this.overlaps = const [],
    this.coreWordCount,
    this.coreUserBookId,
    this.coreStatus = OfficialBookStatus.notAdded,
    this.coreLearned = 0,
    this.coreDueCount = 0,
  });

  final String id;
  final String title;
  final String tagRule;
  final int sortOrder;
  final int wordCount;
  final String license;
  final String source;
  final OfficialBookStatus status;

  /// 加入计划后的 user_book.id（未添加为 null）。
  final String? userBookId;
  final int learned;
  final int dueCount;
  final List<BookOverlap> overlaps;

  /// 核心版词量；null = 这本不提供核心版（高频核心书 / 用户导入词表）。
  final int? coreWordCount;
  final String? coreUserBookId;
  final OfficialBookStatus coreStatus;
  final int coreLearned;
  final int coreDueCount;

  bool get isActive => status == OfficialBookStatus.active;

  bool get coreAvailable => coreWordCount != null;

  bool get hasAnyActive =>
      status == OfficialBookStatus.active ||
      coreStatus == OfficialBookStatus.active;

  /// 词书库卡片：两版词量都要能看到。
  String get subtitle => coreWordCount == null
      ? '$wordCount 词 · $source · $license'
      : '完整 $wordCount 词 · 核心 $coreWordCount 词 · $source · $license';

  String get coreTitle => '$title·核心';

  /// 指定版本的当前状态（核心版不可用时返回 notAdded）。
  OfficialBookStatus statusOf(BookEdition edition) => edition == BookEdition.core
      ? (coreAvailable ? coreStatus : OfficialBookStatus.notAdded)
      : status;

  /// 卡片上的一行重叠提示；无重叠返回 null。
  String? get overlapNotice {
    final first = overlaps.isEmpty ? null : overlaps.first;
    if (first == null) return null;
    final suffix = overlaps.length > 1 ? ' 等 ${overlaps.length} 本' : '';
    return '与《${first.bookName}》重叠 ${first.count} 词$suffix';
  }
}

class OfficialBookAddResult {
  const OfficialBookAddResult({
    required this.userBookId,
    required this.title,
    required this.wordCount,
    required this.resumed,
    required this.learnedBefore,
    this.overlaps = const [],
    this.edition = BookEdition.full,
  });

  final String userBookId;
  final String title;
  final int wordCount;

  /// true = 之前移出过，这次恢复计划（进度保留）。
  final bool resumed;
  final int learnedBefore;
  final List<BookOverlap> overlaps;
  final BookEdition edition;

  String get toastMessage {
    final editionHint = edition == BookEdition.core ? '（核心版）' : '';
    if (resumed) {
      return '《$title》$editionHint已重新加入计划，上次学到 $learnedBefore/$wordCount，接着学即可。';
    }
    if (overlaps.isEmpty) return '已加入《$title》$editionHint，每日 20 个新词';
    final first = overlaps.first;
    final more = overlaps.length > 1 ? ' 等 ${overlaps.length} 本' : '';
    return '已加入《$title》$editionHint。其中 ${first.count} 词你在《${first.bookName}》$more里已学，进度各自独立。';
  }
}

abstract interface class OfficialBookRepository {
  /// 七本官方词书（含用户导入的《28考研刘晓燕》）+ 当前计划状态、进度、重叠提示。
  Future<List<OfficialBookSummary>> list();

  /// 加入计划：首次创建 user_book 并落词条；若曾移出则恢复同一本。
  Future<OfficialBookAddResult> addToPlan(
    String sourceBookId, {
    BookEdition edition = BookEdition.full,
  });

  /// 移出计划：只改状态，不删进度。
  Future<void> removeFromPlan(String userBookId);

  /// 按 source_book_id + 版本查当前计划里的官方词书（含已移除）。
  Future<WordBook?> findOwned(
    String sourceBookId, {
    BookEdition edition = BookEdition.full,
  });
}
