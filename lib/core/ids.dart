import 'package:uuid/uuid.dart';

/// 主键生成抽象。统一 32 位十六进制（UUIDv4 去横线），
/// 便于未来云备份/词书分享时跨设备合并而不撞主键。
abstract interface class IdGenerator {
  String next();
}

final class UuidIdGenerator implements IdGenerator {
  UuidIdGenerator([Uuid? uuid]) : _uuid = uuid ?? const Uuid();

  final Uuid _uuid;

  @override
  String next() => _uuid.v4().replaceAll('-', '');
}

/// 测试与迁移期使用的确定性 ID（仅在单测/脚本里用）。
final class SequentialIdGenerator implements IdGenerator {
  SequentialIdGenerator([this._prefix = 'id']);

  final String _prefix;
  int _seq = 0;

  @override
  String next() => '${_prefix}_${(++_seq).toString().padLeft(8, '0')}';
}
