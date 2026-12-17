import 'package:sqflite/sqflite.dart';

import '../../core/failure.dart';
import 'migrations/migrations.g.dart';

/// 运行时基线版本：v4 的 DDL 是 `db/schema_current.sql`（v4 结构）。
/// v5 起为增量升级：v4 库补 word_book.source_book_id / state 两列。
/// 未来新增 v6 时 baselineSchemaVersion 仍保持 4，v4 以下仍然拒绝。
const int baselineSchemaVersion = 4;

/// 开发期旧库的统一提示。
///
/// v1 从未对外发布，v4 是运行时基线；检测到 v4 以下的库只可能是开发期间
/// 手工建出来的，因此不提供迁移路径，避免把「假迁移」带进正式包。
String legacySchemaMessage(int foundVersion) =>
    '检测到开发期旧库（v$foundVersion）。本项目从未发布旧版本，'
    '不提供旧库迁移，请卸载重装以使用 v$schemaVersion 基线建库。';

String newerSchemaMessage(int foundVersion) =>
    '数据库版本（v$foundVersion）高于当前 App 支持的 v$schemaVersion，'
    '请升级 App。本应用不支持降级安装。';

/// 建库 / 升级执行器。
///
/// 口径（v1 未发布）：
///   * 新装直接执行 v4 基线（`db/schema_current.sql`）；
///   * `db/history/001~004` 只是设计演进记录，不参与运行；
///   * 未来结构变更写 `db/migrations/005_*.sql`，由 `upgrade` 逐版本执行。
class MigrationRunner {
  const MigrationRunner._();

  /// 新装建库：只执行 v4 基线，然后做外键与完整性检查。
  static Future<void> create(DatabaseExecutor db) async {
    for (final sql in baselineStatements) {
      await db.execute(sql);
    }
    await verify(db);
  }

  /// 增量升级：仅支持 v4 基线起向更高版本，v4 以下直接拒绝。
  static Future<void> upgrade(DatabaseExecutor db, int fromVersion, int toVersion) async {
    if (fromVersion < baselineSchemaVersion) {
      throw DatabaseFailure(legacySchemaMessage(fromVersion));
    }

    for (var version = fromVersion + 1; version <= toVersion; version++) {
      final statements = migrationStatements[version];
      if (statements == null) {
        throw StateError('缺少 v$version 的迁移脚本，拒绝以降级方式启动。');
      }
      for (final sql in statements) {
        await db.execute(sql);
      }
    }

    await verify(db);
  }

  /// 完整性 + 外键 + 关键不变量检查。
  static Future<void> verify(DatabaseExecutor db) async {
    final foreignKeyIssues = await db.rawQuery('PRAGMA foreign_key_check');
    if (foreignKeyIssues.isNotEmpty) {
      throw StateError('外键检查失败，前 5 条：${foreignKeyIssues.take(5).toList()}');
    }
    final integrity = await db.rawQuery('PRAGMA integrity_check');
    final result = integrity.isEmpty ? 'empty' : '${integrity.first.values.first}';
    if (result != 'ok') {
      throw StateError('integrity_check 未通过：$result');
    }

    final orphanDefinitions = await _count(
      db,
      '''SELECT COUNT(*) AS c FROM word_definition d
         LEFT JOIN word_item i ON i.id = d.word_item_id
         WHERE i.id IS NULL''',
    );
    if (orphanDefinitions != 0) {
      throw StateError('存在 $orphanDefinitions 条孤儿释义，拒绝继续启动。');
    }

    final emptyKeys = await _count(
      db,
      "SELECT COUNT(*) AS c FROM word_item WHERE word_key IS NULL OR trim(word_key) = ''",
    );
    if (emptyKeys != 0) {
      throw StateError('有 $emptyKeys 个条目缺少 word_key，拒绝继续启动。');
    }
  }

  static Future<int> _count(DatabaseExecutor db, String sql) async {
    final rows = await db.rawQuery(sql);
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }
}
