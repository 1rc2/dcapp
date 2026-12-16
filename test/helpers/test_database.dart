import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wordbook/data/db/app_database.dart';

/// 测试用数据库：桌面 FFI 打开真实 SQLite，临时目录隔离，用完自动清理。
class TestDatabase {
  TestDatabase._(this.database, this.directory);

  final AppDatabase database;
  final Directory directory;

  static Future<TestDatabase> create({String name = 'test.db'}) async {
    sqfliteFfiInit();
    final directory = await Directory.systemTemp.createTemp('wordbook_test_');
    final appDatabase = AppDatabase(
      path: p.join(directory.path, name),
      factory: databaseFactoryFfi,
    );
    // 触发建库 + 迁移，避免每个测试都写一遍。
    await appDatabase.database;
    return TestDatabase._(appDatabase, directory);
  }

  Future<void> dispose() async {
    await database.close();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}
