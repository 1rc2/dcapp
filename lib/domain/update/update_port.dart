import 'update_manifest.dart';

/// 更新检查/下载/安装的可替换端口。
abstract interface class AppUpdater {
  /// 拉取清单并判定。网络不可达、清单损坏都抛 [UpdateFailure]。
  Future<UpdateCheck> check();

  /// 下载安装包并校验 sha1；失败会删掉半成品。
  Future<String> download(
    UpdateManifest manifest, {
    void Function(int received, int? total)? onProgress,
  });

  /// 拉起系统安装器。返回 false 表示需要用户先授权「安装未知应用」。
  Future<bool> install(String apkPath);

  Future<void> openDownloadPage();

  Future<bool> shouldPrompt(UpdateManifest manifest, {required bool forced});

  Future<void> rememberPrompt(UpdateManifest manifest);

  Future<DateTime?> lastCheckAt();
}

/// 更新相关失败：message 可直接展示给用户。
class UpdateFailure implements Exception {
  const UpdateFailure(this.message, {this.isNetwork = false});

  final String message;
  final bool isNetwork;

  @override
  String toString() => message;
}
