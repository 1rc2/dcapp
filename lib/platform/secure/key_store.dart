import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 密钥存储端口。数据库只保存 key_ref（例如 `ai.key.<configId>`）。
abstract interface class SecureKeyStore {
  Future<String?> read(String ref);
  Future<void> write(String ref, String value);
  Future<void> delete(String ref);
}

/// Android 走 Keystore/EncryptedSharedPreferences，iOS 走 Keychain。
///
/// 注意两个真实坑：
///   * iOS 卸载重装后 Keychain 可能仍保留旧密钥，需要「重置配置」入口；
///   * Android 恢复备份/改锁屏后 Keystore 可能失效，read 抛异常时要提示重填，
///     不能把异常当成「没有密钥」静默处理。
class FlutterSecureKeyStore implements SecureKeyStore {
  const FlutterSecureKeyStore([this._storage = const FlutterSecureStorage()]);

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String ref) => _storage.read(key: ref);

  @override
  Future<void> write(String ref, String value) => _storage.write(key: ref, value: value);

  @override
  Future<void> delete(String ref) => _storage.delete(key: ref);
}
