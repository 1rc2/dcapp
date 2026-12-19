import 'update_manifest.dart';

/// 下载进度：UI 用来显示速度、大小与剩余时间。
class DownloadProgress {
  const DownloadProgress({
    required this.received,
    required this.total,
    required this.speed,
    required this.sourceIndex,
    required this.sourceCount,
  });

  /// 已下载字节（续传时含上次的部分）。
  final int received;

  /// 总字节；服务器没给 Content-Length 时用清单里的 size。
  final int total;

  /// 瞬时速度（字节/秒）。
  final double speed;

  final int sourceIndex;
  final int sourceCount;

  double get fraction => total <= 0 ? 0 : (received / total).clamp(0.0, 1.0);

  /// 剩余时间；速度为 0 时返回 null。
  Duration? get remaining {
    if (speed <= 0 || total <= received) return null;
    return Duration(seconds: ((total - received) / speed).ceil());
  }
}

class DownloadOutcome {
  const DownloadOutcome.completed(this.path) : paused = false;

  const DownloadOutcome.paused() : path = null, paused = true;

  final String? path;
  final bool paused;
}

/// 下载失败：message 可直接展示；checksum 表示校验不通过。
class DownloadFailure implements Exception {
  const DownloadFailure(
    this.message, {
    this.kind = DownloadFailureKind.network,
  });

  final String message;
  final DownloadFailureKind kind;

  bool get isChecksum => kind == DownloadFailureKind.checksum;

  @override
  String toString() => message;
}

enum DownloadFailureKind { network, checksum, storage, unsupported }

/// 拉起系统安装器的结果。
///
/// 0.14.2：原生侧本来就能区分「没授权」与「拉不起来」，这里把原因带上来，
/// 更新页才能给出准确说明并保留浏览器兜底入口。
enum InstallResult {
  launched('系统安装器已拉起'),
  permissionDenied('还没允许「安装未知应用」，系统安装器无法安装'),
  installerUnavailable('系统安装器没能拉起，可能被系统或安全软件拦截'),
  unsupported('当前平台不支持应用内安装');

  const InstallResult(this.reason);

  /// 可直接展示给用户的原因。
  final String reason;

  bool get ok => this == InstallResult.launched;
}

/// 更新检查/下载/安装的可替换端口。
abstract interface class AppUpdater {
  /// 拉取清单并判定。网络不可达、清单损坏都抛 [UpdateFailure]。
  Future<UpdateCheck> check();

  /// 设备支持的 ABI（Android 按系统声明顺序）。
  Future<List<String>> deviceAbis();

  /// 下载指定安装包：[startSource] 用于「换源重试」，保留已下载部分；
  /// [isPaused] 返回 true 时尽快停下并返回 [DownloadOutcome.paused]。
  Future<DownloadOutcome> download(
    UpdatePackage package, {
    int startSource = 0,
    void Function(DownloadProgress progress)? onProgress,
    required bool Function() isPaused,
  });

  /// 拉起系统安装器。非 [InstallResult.launched] 时 UI 给出原因并保留浏览器兜底。
  Future<InstallResult> install(String apkPath);

  Future<void> openDownloadPage();

  Future<bool> shouldPrompt(UpdateManifest manifest, {required bool forced});

  Future<void> rememberPrompt(UpdateManifest manifest);

  Future<DateTime?> lastCheckAt();
}

/// 更新检查失败：message 可直接展示给用户。
class UpdateFailure implements Exception {
  const UpdateFailure(this.message, {this.isNetwork = false});

  final String message;
  final bool isNetwork;

  @override
  String toString() => message;
}
