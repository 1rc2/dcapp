import 'package:sqflite/sqflite.dart';

import '../../core/clock.dart';
import '../../core/failure.dart';
import '../../core/ids.dart';
import '../../domain/ai/ai_presets.dart';
import '../../domain/ai/ai_provider.dart';
import '../../platform/secure/key_store.dart';
import '../db/app_database.dart';

/// AI 服务商配置仓储。
///
/// 安全边界（06 文档 A1.2）：
///   * 数据库只写 `key_ref`，绝不保存 Key 明文；
///   * 同一时间只允许一条启用配置（`ux_ai_provider_active` 唯一索引兜底）；
///   * 删除配置时先删安全存储里的 Key，再软删除记录。
class SqliteAiProviderRepository implements AiProviderRepository {
  SqliteAiProviderRepository({
    required AppDatabase database,
    required SecureKeyStore keyStore,
    required IdGenerator ids,
    Clock clock = const SystemClock(),
  }) : _database = database,
       _keyStore = keyStore,
       _ids = ids,
       _clock = clock;

  final AppDatabase _database;
  final SecureKeyStore _keyStore;
  final IdGenerator _ids;
  final Clock _clock;

  static const String _table = 'ai_provider_config';

  static String keyRefFor(String configId) => 'ai.key.$configId';

  @override
  Future<List<AiProviderConfig>> list() async {
    final db = await _database.database;
    final rows = await db.query(
      _table,
      where: 'deleted_at IS NULL',
      orderBy: 'is_active DESC, updated_at DESC',
    );
    return rows.map(_fromRow).toList(growable: false);
  }

  @override
  Future<AiProviderConfig?> active() async {
    final db = await _database.database;
    final rows = await db.query(
      _table,
      where: 'deleted_at IS NULL AND is_active = 1',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _fromRow(rows.first);
  }

  @override
  Future<AiProviderConfig> save(
    AiProviderDraft draft, {
    String? apiKey,
    bool activate = true,
  }) async {
    final baseUrl = normalizeBaseUrl(draft.baseUrl);
    final issue = validateAiConfig(
      baseUrl: baseUrl,
      model: draft.model,
      apiKey: apiKey ?? '',
      keyRequired: false,
    );
    if (issue != null) {
      throw ValidationFailure(issue.message, field: issue.field);
    }

    final db = await _database.database;
    final now = _clock.now().millisecondsSinceEpoch;
    final existing = await _findExisting(db, draft);
    final id = existing?['id'] as String? ?? _ids.next();
    final keyRef = existing?['key_ref'] as String? ?? keyRefFor(id);
    final trimmedKey = apiKey?.trim() ?? '';

    if (trimmedKey.isNotEmpty) {
      await _keyStore.write(keyRef, trimmedKey);
    }

    await db.transaction((txn) async {
      if (activate) {
        await txn.update(_table, {'is_active': 0}, where: 'is_active = 1');
      }
      final values = <String, Object?>{
        'provider': draft.providerId,
        'display_name': draft.displayName,
        'base_url': baseUrl,
        'model': draft.model.trim(),
        'max_tokens': draft.maxTokens,
        'temperature': draft.temperature,
        'is_active': activate ? 1 : 0,
        'key_ref': keyRef,
        'updated_at': now,
        'deleted_at': null,
      };
      if (existing == null) {
        await txn.insert(_table, {...values, 'id': id, 'created_at': now});
      } else {
        await txn.update(_table, values, where: 'id = ?', whereArgs: [id]);
      }
    });

    final rows = await db.query(
      _table,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return _fromRow(rows.first);
  }

  @override
  Future<String?> readKey(AiProviderConfig config) async {
    if (config.keyRef.isEmpty) return null;
    try {
      return await _keyStore.read(config.keyRef);
    } on Object {
      throw const AiKeyUnavailable('密钥读取失败，可能是系统安全存储被重置，请重新填写 Key。');
    }
  }

  @override
  Future<void> clear() async {
    final db = await _database.database;
    final rows = await db.query(_table, where: 'deleted_at IS NULL');
    final now = _clock.now().millisecondsSinceEpoch;
    for (final row in rows) {
      final keyRef = row['key_ref'] as String?;
      if (keyRef != null && keyRef.isNotEmpty) {
        try {
          await _keyStore.delete(keyRef);
        } on Object {
          // 安全存储不可用时也要允许用户清空配置，避免卡死在「删不掉」。
        }
      }
    }
    await db.update(_table, {
      'deleted_at': now,
      'is_active': 0,
      'updated_at': now,
    }, where: 'deleted_at IS NULL');
  }

  @override
  Future<void> markTested(String configId, {required bool ok}) async {
    final db = await _database.database;
    await db.update(
      _table,
      {
        'last_tested_at': _clock.now().millisecondsSinceEpoch,
        'last_test_ok': ok ? 1 : 0,
        'updated_at': _clock.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [configId],
    );
  }

  Future<Map<String, Object?>?> _findExisting(
    Database db,
    AiProviderDraft draft,
  ) async {
    if (draft.id != null) {
      final rows = await db.query(
        _table,
        where: 'id = ?',
        whereArgs: [draft.id],
        limit: 1,
      );
      if (rows.isNotEmpty) return rows.first;
    }
    final rows = await db.query(
      _table,
      where: 'provider = ? AND deleted_at IS NULL',
      whereArgs: [draft.providerId],
      orderBy: 'updated_at DESC',
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  static AiProviderConfig _fromRow(Map<String, Object?> row) {
    return AiProviderConfig(
      id: row['id'] as String,
      providerId: row['provider'] as String,
      displayName: row['display_name'] as String,
      baseUrl: row['base_url'] as String,
      model: row['model'] as String,
      keyRef: (row['key_ref'] as String?) ?? '',
      maxTokens: (row['max_tokens'] as num?)?.toInt() ?? 2048,
      temperature: (row['temperature'] as num?)?.toDouble() ?? 0.7,
      isActive: ((row['is_active'] as num?)?.toInt() ?? 0) == 1,
      lastTestedAt: row['last_tested_at'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              (row['last_tested_at'] as num).toInt(),
            ),
      lastTestOk: row['last_test_ok'] == null
          ? null
          : (row['last_test_ok'] as num).toInt() == 1,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (row['created_at'] as num).toInt(),
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        (row['updated_at'] as num).toInt(),
      ),
    );
  }
}
