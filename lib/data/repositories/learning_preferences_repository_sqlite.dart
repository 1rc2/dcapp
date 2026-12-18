import 'package:sqflite/sqflite.dart';

import '../../core/clock.dart';
import '../../domain/settings/learning_preferences.dart';
import '../db/app_database.dart';

/// 学习偏好仓储：`app_settings` 单行表（id = 1）。
///
/// 读取时缺行会自动补一行默认值（AC-2339：用户或异常删行后启动不崩）；
/// 写入用 upsert，避免多个页面同时保存时出现「更新 0 行」。
class SqliteLearningPreferencesRepository
    implements LearningPreferencesRepository {
  SqliteLearningPreferencesRepository({
    required AppDatabase database,
    Clock clock = const SystemClock(),
  })  : _database = database,
        _clock = clock;

  final AppDatabase _database;
  final Clock _clock;

  @override
  Future<LearningPreferences> load() async {
    final db = await _database.database;
    final rows = await db.query(
      'app_settings',
      where: 'id = 1',
      limit: 1,
    );
    if (rows.isEmpty) {
      await save(LearningPreferences.defaults);
      return LearningPreferences.defaults;
    }
    return LearningPreferences.fromRow(rows.first);
  }

  @override
  Future<void> save(LearningPreferences preferences) async {
    final db = await _database.database;
    final values = {
      ...preferences.toRow(),
      'updated_at': _clock.now().toIso8601String(),
    };
    final updated = await db.update(
      'app_settings',
      values,
      where: 'id = 1',
    );
    if (updated == 0) {
      await db.insert(
        'app_settings',
        {'id': 1, ...values},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }
}
