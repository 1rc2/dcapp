import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../core/clock.dart';
import '../../core/text/word_normalizer.dart';
import '../../core/failure.dart';
import '../../core/ids.dart';
import '../../domain/import/import_models.dart';
import '../db/app_database.dart';

/// 把预览结果一次性写入词书。
///
/// 硬性约束（对应 PRD「不静默截断」）：
///   * 全部行在**一个事务**里写完，任何一步失败整体回滚；
///   * 写完立刻用 import_session_id 反查条数，对不上就抛错回滚；
///   * session 记录 total/inserted/skipped/error 与错误行号，供事后追溯；
///   * 支持按 session 撤销（软删除，不物理删用户数据）。
class ImportCommitService {
  ImportCommitService({
    required AppDatabase database,
    required IdGenerator ids,
    required Clock clock,
  })  : _database = database,
        _ids = ids,
        _clock = clock;

  final AppDatabase _database;
  final IdGenerator _ids;
  final Clock _clock;

  static const int _maxPersistedIssues = 200;

  Future<ImportCommitResult> commit({
    required String wordBookId,
    required ImportPreview preview,
  }) async {
    final rows = preview.importableRows;
    if (rows.isEmpty) {
      throw const ValidationFailure('没有可导入的行，请先修正预览页中的错误。');
    }

    final db = await _database.database;
    final bookRows = await db.query(
      'word_book',
      columns: ['source_book_id'],
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [wordBookId],
      limit: 1,
    );
    if (bookRows.isEmpty) {
      throw const ValidationFailure('词书不存在或已删除。');
    }
    if (bookRows.first['source_book_id'] != null) {
      throw const ValidationFailure('官方词书是只读的，不能追加导入。想改内容请导出后导入成自己的词书。');
    }
    final sessionId = _ids.next();
    final now = _clock.now();
    final expectedDefinitions =
        rows.fold<int>(0, (sum, row) => sum + (row.definition == null ? 0 : 1) + row.supplements.length);
    final stopwatch = Stopwatch()..start();

    try {
      await db.transaction((txn) async {
        await txn.insert('import_session', {
          'id': sessionId,
          'word_book_id': wordBookId,
          'mode': preview.mode.code,
          'file_name': preview.fileName,
          'encoding': preview.encoding.label,
          'delimiter': preview.delimiter.code,
          'total_rows': preview.stats.totalRows,
          'inserted_rows': 0,
          'skipped_rows': preview.rows.length - rows.length,
          'error_rows': preview.stats.errorRows,
          'errors_json': _encodeIssues(preview),
          'status': 'committing',
          'created_at': now.millisecondsSinceEpoch,
        });

        // 追加导入接在已有最大值之后；完整导入写 0..n-1。
        final maxRows = await txn.rawQuery(
          'SELECT COALESCE(MAX(position), -1) AS m FROM word_item WHERE word_book_id = ?',
          [wordBookId],
        );
        var nextPosition = ((maxRows.first['m'] as num?)?.toInt() ?? -1) + 1;

        // 0.8：追加导入如果带单元/小节标记，单元编号也接在已有之后，
        // 否则新批次的词会被并进旧单元 0，分组展示就错位了。
        final maxUnitRows = await txn.rawQuery(
          'SELECT COALESCE(MAX(unit_index), -1) AS m FROM word_item WHERE word_book_id = ?',
          [wordBookId],
        );
        final maxUnitIndex = ((maxUnitRows.first['m'] as num?)?.toInt() ?? -1);
        final hasStructure = rows.any(
          (row) =>
              row.unitIndex != 0 ||
              row.unitTitle != null ||
              row.sectionIndex != 0 ||
              row.sectionTitle != null,
        );
        final unitOffset = hasStructure && maxUnitIndex >= 0 ? maxUnitIndex + 1 : 0;

        final batch = txn.batch();
        for (final row in rows) {
          final source = row.definitionSource;
          if (row.definition != null && source == null) {
            throw StateError('释义来源缺失：${row.line} 行 ${row.word}');
          }
          final itemId = _ids.next();
          batch.insert('word_item', {
            'id': itemId,
            'word_book_id': wordBookId,
            'word': row.word,
            'word_key': row.wordKey,
            'position': nextPosition++,
            'unit_index': row.unitIndex + unitOffset,
            'unit_title': row.unitTitle,
            'section_index': row.sectionIndex,
            'section_title': row.sectionTitle,
            'phonetic': null,
            'extend': null,
            'note': null,
            'status': 'new',
            'ease_factor': 2.5,
            'interval_days': 0,
            'repetitions': 0,
            'lapses': 0,
            'next_review_at': null,
            'last_review_at': null,
            'ai_mastery_score': null,
            'ai_mastery_level': null,
            'ai_mastery_at': null,
            'user_marked_level': null,
            'import_session_id': sessionId,
            'created_at': now.millisecondsSinceEpoch,
            'updated_at': now.millisecondsSinceEpoch,
            'deleted_at': null,
          });
          if (row.definition != null) {
            batch.insert('word_definition', {
              'id': _ids.next(),
              'word_item_id': itemId,
              'text': row.definition,
              'source': source!.dbValue,
              'position': 0,
              'text_key': normalizeDefinitionKey(row.definition!),
              'created_at': now.millisecondsSinceEpoch,
              'updated_at': now.millisecondsSinceEpoch,
              'deleted_at': null,
            });
          }
          for (var index = 0; index < row.supplements.length; index++) {
            final supplement = row.supplements[index];
            batch.insert('word_definition', {
              'id': _ids.next(),
              'word_item_id': itemId,
              'text': supplement.text,
              'source': supplement.source.dbValue,
              'position': index + 1,
              'text_key': normalizeDefinitionKey(supplement.text),
              'created_at': now.millisecondsSinceEpoch,
              'updated_at': now.millisecondsSinceEpoch,
              'deleted_at': null,
            });
          }
        }
        await batch.commit(noResult: true);

        final inserted = await _count(
          txn,
          'SELECT COUNT(*) AS c FROM word_item WHERE import_session_id = ?',
          [sessionId],
        );
        final definitions = await _count(
          txn,
          '''SELECT COUNT(*) AS c FROM word_definition d
             JOIN word_item i ON i.id = d.word_item_id
             WHERE i.import_session_id = ?''',
          [sessionId],
        );

        if (inserted != rows.length || definitions != expectedDefinitions) {
          throw StateError(
            '写入校验失败：期望 $rows.length 词 / $expectedDefinitions 释义，'
            '实际 $inserted 词 / $definitions 释义。',
          );
        }

        await txn.update(
          'import_session',
          {'inserted_rows': inserted, 'status': 'committed'},
          where: 'id = ?',
          whereArgs: [sessionId],
        );
        await txn.update(
          'word_book',
          {'updated_at': now.millisecondsSinceEpoch},
          where: 'id = ?',
          whereArgs: [wordBookId],
        );
      });
    } on Object {
      // 事务已回滚，session 记录也不存在；单独补一条失败记录便于排查。
      await _recordFailure(db, preview, wordBookId, sessionId, now);
      rethrow;
    }

    stopwatch.stop();
    return ImportCommitResult(
      sessionId: sessionId,
      insertedItems: rows.length,
      insertedDefinitions: expectedDefinitions,
      skippedRows: preview.rows.length - rows.length,
      elapsed: stopwatch.elapsed,
    );
  }

  /// 撤销一次导入：软删除该 session 写入的单词与释义，复习流水保留。
  Future<int> undo(String sessionId) async {
    final db = await _database.database;
    final now = _clock.now().millisecondsSinceEpoch;
    return db.transaction((txn) async {
      await txn.rawUpdate(
        '''UPDATE word_definition SET deleted_at = ?
           WHERE word_item_id IN (SELECT id FROM word_item WHERE import_session_id = ?)''',
        [now, sessionId],
      );
      final affected = await txn.rawUpdate(
        'UPDATE word_item SET deleted_at = ?, updated_at = ? WHERE import_session_id = ?',
        [now, now, sessionId],
      );
      return affected;
    });
  }

  Future<void> _recordFailure(
    Database db,
    ImportPreview preview,
    String wordBookId,
    String sessionId,
    DateTime now,
  ) async {
    try {
      await db.insert(
        'import_session',
        {
          'id': sessionId,
          'word_book_id': wordBookId,
          'mode': preview.mode.code,
          'file_name': preview.fileName,
          'encoding': preview.encoding.label,
          'delimiter': preview.delimiter.code,
          'total_rows': preview.stats.totalRows,
          'inserted_rows': 0,
          'skipped_rows': preview.rows.length,
          'error_rows': preview.stats.errorRows,
          'errors_json': _encodeIssues(preview),
          'status': 'failed',
          'created_at': now.millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } on Object {
      // 失败记录本身失败不应掩盖原始错误
    }
  }

  String? _encodeIssues(ImportPreview preview) {
    final issues = preview.issues
        .where((issue) => issue.severity != IssueSeverity.info)
        .take(_maxPersistedIssues)
        .map((issue) => issue.toJson())
        .toList(growable: false);
    return issues.isEmpty ? null : jsonEncode(issues);
  }

  static Future<int> _count(DatabaseExecutor db, String sql, List<Object?> args) async {
    final rows = await db.rawQuery(sql, args);
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }
}
