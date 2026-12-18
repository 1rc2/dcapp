import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../../core/failure.dart';
import 'migration_runner.dart';
import 'migrations/migrations.g.dart';

/// 数据库入口。全 App 只保留一个连接，写操作串行化，避免 SQLite 锁竞争。
///
/// 版本策略（v1 未发布，v5 为当前运行时结构）：
///   * 库不存在 → 只执行当前基线建库（[MigrationRunner.create]）；
///   * user_version == 5 → 正常打开；
///   * user_version > 5 → 提示升级 App，不降级、不猜结构；
///   * user_version < 4 → 开发期手造库，提示卸载重装，不提供迁移；
///   * v4 → v5 增量升级（补官方词书列），升级前备份主库（含 -wal / -shm），保留最近两份。
class AppDatabase {
  AppDatabase({
    this.databaseName = 'wordbook.db',
    DatabaseFactory? factory,
    String? path,
  })  : _factory = factory,
        _path = path;

  final String databaseName;
  final DatabaseFactory? _factory;
  final String? _path;

  Database? _database;
  String? _resolvedPath;

  DatabaseFactory get _resolvedFactory => _factory ?? databaseFactory;

  /// 实际数据库文件路径；测试里可用构造参数覆盖。
  Future<String> get databasePath async =>
      _resolvedPath ??= _path ?? p.join(await _resolvedFactory.getDatabasesPath(), databaseName);

  Future<Database> get database async => _database ??= await _open();

  Future<String> get backupDirectoryPath async =>
      p.join(p.dirname(await databasePath), 'backups');

  Future<Database> _open() async {
    final factory = _resolvedFactory;
    final path = await databasePath;
    final existed = await factory.databaseExists(path);

    var existingVersion = 0;
    if (existed) {
      existingVersion = await _readUserVersion(factory, path);
      if (existingVersion > schemaVersion) {
        throw DatabaseFailure(newerSchemaMessage(existingVersion));
      }
      if (existingVersion < baselineSchemaVersion && await File(path).length() > 0) {
        throw DatabaseFailure(legacySchemaMessage(existingVersion));
      }
      // 仅从 v4 基线向未来版本升级时才在打开前备份。
      if (existingVersion >= baselineSchemaVersion && existingVersion < schemaVersion) {
        await backupDatabase();
      }
    }

    final db = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onConfigure: (db) async {
          // 未来增量迁移若需重建表，外键在事务外关闭，onOpen 再打开。
          await db.execute('PRAGMA foreign_keys = OFF');
        },
        onCreate: (db, version) => MigrationRunner.create(db),
        onUpgrade: (db, oldVersion, newVersion) =>
            MigrationRunner.upgrade(db, oldVersion, newVersion),
        onOpen: (db) => db.execute('PRAGMA foreign_keys = ON'),
      ),
    );
    _database = db;
    return db;
  }

  Future<void> close() async {
    await _database?.close();
    _database = null;
    _resolvedPath = null;
  }

  /// 主动完整性检查：启动自检或「数据库健康检查」入口使用。
  Future<void> verifyIntegrity() async {
    await MigrationRunner.verify(await database);
  }

  /// 读取已有库的 `PRAGMA user_version`。返回 0 表示空库或未打版本戳的库。
  Future<int> _readUserVersion(DatabaseFactory factory, String path) async {
    final Database probe;
    try {
      probe = await factory.openDatabase(path);
    } on DatabaseException catch (error) {
      throw DatabaseFailure(
        '数据库文件无法打开，可能已损坏。可尝试从备份恢复或重装应用。',
        cause: error,
      );
    }
    try {
      final rows = await probe.rawQuery('PRAGMA user_version');
      return (rows.first.values.first as num?)?.toInt() ?? 0;
    } finally {
      await probe.close();
    }
  }

  /// 备份主库（含 -wal / -shm），只保留最近两组。
  ///
  /// 供未来 v5+ 升级前调用，也可作为 P0「导出/备份提醒」的底层能力。
  /// 返回主库备份文件；数据库尚不存在时返回 null。
  Future<File?> backupDatabase() async {
    final path = await databasePath;
    final source = File(path);
    if (!await source.exists()) return null;

    // WAL 模式下，只有「没有进行中的写事务」时拷文件才是安全的。
    // 先 checkpoint 把 -wal 合回主库，再整组拷贝，避免拷到半新半旧的库。
    try {
      await _database?.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    } on Object {
      // 没有连接或库只读时忽略：下面仍会连 -wal 一起拷。
    }

    final backupDir = Directory(await backupDirectoryPath);
    await backupDir.create(recursive: true);
    final timestamp = DateTime.now().toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final fileName = p.basename(path);
    File? mainBackup;

    for (final suffix in const ['', '-wal', '-shm']) {
      final file = File('$path$suffix');
      if (!await file.exists()) continue;
      final target = await file.copy(p.join(backupDir.path, '$fileName.$timestamp$suffix'));
      if (suffix.isEmpty) mainBackup = target;
    }
    await _pruneBackups(backupDir);
    return mainBackup;
  }

  /// 按「主库 + -wal + -shm 算一组」清理，只保留最近两组。
  Future<void> _pruneBackups(Directory backupDir) async {
    final files = await backupDir
        .list()
        .where((entity) => entity is File)
        .cast<File>()
        .toList();

    final groups = <String, List<File>>{};
    for (final file in files) {
      var base = file.path;
      for (final suffix in const ['-wal', '-shm']) {
        if (base.endsWith(suffix)) {
          base = base.substring(0, base.length - suffix.length);
          break;
        }
      }
      groups.putIfAbsent(base, () => []).add(file);
    }

    final ordered = groups.entries.toList()
      ..sort((a, b) {
        final aTime = a.value.first.statSync().modified;
        final bTime = b.value.first.statSync().modified;
        return bTime.compareTo(aTime);
      });
    for (final group in ordered.skip(2)) {
      for (final file in group.value) {
        await file.delete();
      }
    }
  }

  /// 可用备份（只列主库文件，-wal / -shm 随主库一起恢复）。
  Future<List<File>> listBackups() async {
    final dir = Directory(await backupDirectoryPath);
    if (!await dir.exists()) return const [];
    final files = await dir
        .list()
        .where((entity) => entity is File)
        .cast<File>()
        .where((file) => !file.path.endsWith('-wal') && !file.path.endsWith('-shm'))
        .toList();
    files.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    return files;
  }

  /// 从备份恢复：先校验版本，再关连接覆盖主库并清掉 -wal / -shm。
  ///
  /// 恢复是破坏性操作，因此做两道保险：
  ///   * 备份版本高于当前 App 支持的版本 → 直接拒绝，绝不先删当前库；
  ///   * 覆盖后自检失败 → 把恢复前的库原样还回去，别把用户留在打不开的库上。
  Future<void> restoreBackup(File backup) async {
    if (!await backup.exists()) {
      throw FileSystemException('备份文件不存在', backup.path);
    }
    final backupVersion = await _readUserVersion(_resolvedFactory, backup.path);
    if (backupVersion > schemaVersion) {
      throw DatabaseFailure(newerSchemaMessage(backupVersion));
    }
    if (backupVersion < baselineSchemaVersion && await backup.length() > 0) {
      throw DatabaseFailure(legacySchemaMessage(backupVersion));
    }

    final path = await databasePath;
    final rollbackDir = await Directory.systemTemp.createTemp('wordbook_restore_');
    const suffixes = ['', '-wal', '-shm'];
    for (final suffix in suffixes) {
      final source = File('$path$suffix');
      if (await source.exists()) {
        await source.copy(p.join(rollbackDir.path, 'wordbook.db$suffix'));
      }
    }

    try {
      await close();
      await Directory(p.dirname(path)).create(recursive: true);
      for (final suffix in suffixes) {
        final target = File('$path$suffix');
        if (await target.exists()) await target.delete();
      }
      await backup.copy(path);
      final wal = File('${backup.path}-wal');
      if (await wal.exists()) await wal.copy('$path-wal');
      final shm = File('${backup.path}-shm');
      if (await shm.exists()) await shm.copy('$path-shm');

      // 恢复完立刻自检：备份文件损坏要在此时报出来，而不是等下次打开才崩。
      await verifyIntegrity();
    } on Object {
      await close();
      for (final suffix in suffixes) {
        final target = File('$path$suffix');
        if (await target.exists()) await target.delete();
        final staged = File(p.join(rollbackDir.path, 'wordbook.db$suffix'));
        if (await staged.exists()) await staged.copy('$path$suffix');
      }
      rethrow;
    } finally {
      try {
        await rollbackDir.delete(recursive: true);
      } on Object {
        // 临时目录清不掉不影响恢复结果。
      }
    }
  }
}
