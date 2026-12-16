import 'package:sqflite/sqflite.dart';

import '../../core/clock.dart';
import '../../domain/repositories/repositories.dart';
import '../db/app_database.dart';

/// 设置 KV 仓储。
///
/// v4 基线只建表、不写种子数据（新装只执行 db/schema_current.sql），
/// 默认值因此放在代码里：读取时库中无记录就回落到 [defaults]，
/// 用户一旦修改才落库。这样默认值只有一处，不会出现「迁移种子」与代码两套。
class SqliteSettingsRepository implements SettingsRepository {
  SqliteSettingsRepository({
    required AppDatabase database,
    Clock clock = const SystemClock(),
  })  : _database = database,
        _clock = clock;

  final AppDatabase _database;
  final Clock _clock;

  /// 与历史 002 种子保持一致的默认值。
  static const Map<String, String> defaults = {
    'definition.bold_mode': 'source',
    'tts.enabled': '1',
    'tts.rate': '0.45',
    'tts.voice_locale': 'en-US',
    'review.day_start_hour': '4',
    'ai.fill_definition_enabled': '0',
    'dict.version': '0',
  };

  @override
  Future<String?> read(String key) async {
    final db = await _database.database;
    final rows = await db.query(
      'app_setting',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return defaults[key];
    return rows.first['value'] as String?;
  }

  @override
  Future<void> write(String key, String value) async {
    final db = await _database.database;
    await db.insert(
      'app_setting',
      {
        'key': key,
        'value': value,
        'updated_at': _clock.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<int> readInt(String key, {required int fallback}) async {
    final raw = await read(key);
    return raw == null ? fallback : (int.tryParse(raw) ?? fallback);
  }

  @override
  Future<bool> readBool(String key, {required bool fallback}) async {
    final raw = await read(key);
    if (raw == null) return fallback;
    return raw == '1' || raw.toLowerCase() == 'true';
  }
}
