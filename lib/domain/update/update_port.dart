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
  const DownloadOutcome.completed(this.path)
    : paused = false,
      cancelled = false;

  const DownloadOutcome.paused()
    : path = null,
      paused = true,
      cancelled = false;

  const DownloadOutcome.cancelled()
    : path = null,
      paused = false,
      cancelled = true;

  final String? path;
  final bool paused;
  final bool cancelled;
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

/// 下载任务的真实状态。
///
/// 前台服务（Android）在后台下载时，Dart 侧只持有这份快照：
/// 页面显示什么、能不能暂停/取消，全部由它决定，避免 UI 自己猜。
enum UpdateDownloadStatus {
  idle('未开始'),
  downloading('下载中'),
  paused('已暂停'),
  verifying('校验中'),
  readyToInstall('待安装'),
  failed('已失败'),
  cancelled('已取消');

  const UpdateDownloadStatus(this.label);

  /// 可直接展示的中文状态。
  final String label;

  /// 正在跑（占着下载线程/前台服务）。
  bool get isActive =>
      this == UpdateDownloadStatus.downloading ||
      this == UpdateDownloadStatus.verifying;

  /// 还没结束，但当前没在跑：可以点「继续下载」。
  bool get isResumable =>
      this == UpdateDownloadStatus.paused ||
      this == UpdateDownloadStatus.failed ||
      this == UpdateDownloadStatus.cancelled;

  bool get isDone => this == UpdateDownloadStatus.readyToInstall;

  static UpdateDownloadStatus? tryParse(Object? raw) {
    if (raw is! String) return null;
    for (final status in UpdateDownloadStatus.values) {
      if (status.name == raw) return status;
    }
    return null;
  }
}

/// 下载状态快照：原生前台服务与 Dart 内部下载器共用同一套口径。
///
/// 序列化键名同时供原生 map 与本地断点存档使用（`toJson` / [tryParse]）。
class DownloadSnapshot {
  const DownloadSnapshot({
    required this.status,
    required this.received,
    required this.total,
    required this.updatedAt,
    this.speed = 0,
    this.sourceIndex = 0,
    this.sourceCount = 1,
    this.sha1 = '',
    this.path,
    this.message,
    this.kind,
  });

  final UpdateDownloadStatus status;

  /// 已落盘字节（断点续传时含上次的部分）。
  final int received;

  final int total;

  /// 瞬时速度（字节/秒）。
  final double speed;

  final int sourceIndex;
  final int sourceCount;

  /// 任务对应的安装包 sha1：用来判断快照是不是当前这个包的。
  final String sha1;

  /// 下载完成后的本地路径。
  final String? path;

  /// 失败/中断原因，可直接展示。
  final String? message;

  /// 失败类型（`checksum` / `storage` / `network`），与 [DownloadFailureKind] 同名。
  final String? kind;

  /// 状态最后更新时间（原生时钟），用于丢弃乱序到达的旧事件。
  final DateTime updatedAt;

  double get fraction => total <= 0 ? 0 : (received / total).clamp(0.0, 1.0);

  Duration? get remaining {
    if (speed <= 0 || total <= received) return null;
    return Duration(seconds: ((total - received) / speed).ceil());
  }

  bool get hasBytes => received > 0;

  DownloadSnapshot copyWith({
    UpdateDownloadStatus? status,
    int? received,
    int? total,
    double? speed,
    int? sourceIndex,
    int? sourceCount,
    String? sha1,
    String? path,
    String? message,
    String? kind,
    DateTime? updatedAt,
  }) {
    return DownloadSnapshot(
      status: status ?? this.status,
      received: received ?? this.received,
      total: total ?? this.total,
      speed: speed ?? this.speed,
      sourceIndex: sourceIndex ?? this.sourceIndex,
      sourceCount: sourceCount ?? this.sourceCount,
      sha1: sha1 ?? this.sha1,
      path: path ?? this.path,
      message: message ?? this.message,
      kind: kind ?? this.kind,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toJson() => {
    'status': status.name,
    'received': received,
    'total': total,
    'speed': speed,
    'sourceIndex': sourceIndex,
    'sourceCount': sourceCount,
    'sha1': sha1,
    'path': path,
    'message': message,
    'kind': kind,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
  };

  /// 容错解析：字段缺失/类型不对都返回 null（当作没有断点）。
  static DownloadSnapshot? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final status = UpdateDownloadStatus.tryParse(raw['status']);
    if (status == null) return null;
    final received = _asInt(raw['received']);
    final total = _asInt(raw['total']);
    if (received == null || total == null || received < 0 || total < 0) {
      return null;
    }
    final updatedAt = _asInt(raw['updatedAt']);
    return DownloadSnapshot(
      status: status,
      received: received,
      total: total,
      speed: _asDouble(raw['speed']) ?? 0,
      sourceIndex: _asInt(raw['sourceIndex']) ?? 0,
      sourceCount: _asInt(raw['sourceCount']) ?? 1,
      sha1: raw['sha1'] is String ? raw['sha1'] as String : '',
      path: raw['path'] is String ? raw['path'] as String : null,
      message: raw['message'] is String ? raw['message'] as String : null,
      kind: raw['kind'] is String ? raw['kind'] as String : null,
      updatedAt: updatedAt == null
          ? DateTime.fromMillisecondsSinceEpoch(0)
          : DateTime.fromMillisecondsSinceEpoch(updatedAt),
    );
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static double? _asDouble(Object? value) {
    if (value is double) return value;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }
}

/// 把多路子事件合成「当前真实状态」，顺带丢掉乱序到达的旧事件。
///
/// 原生前台服务、进度回调、冷启动恢复都会喂快照进来；
/// 只有比当前更新（updatedAt 更晚）或换了任务的快照才会被采纳。
class DownloadStateReducer {
  DownloadSnapshot? _current;

  DownloadSnapshot? get current => _current;

  /// 返回 true 表示状态有变化，UI 需要刷新。
  bool apply(DownloadSnapshot next) {
    final current = _current;
    if (current != null) {
      // 换任务（sha1 不同）直接覆盖；同一任务只看时间戳防乱序。
      if (current.sha1 == next.sha1 &&
          next.updatedAt.isBefore(current.updatedAt)) {
        return false;
      }
      if (_sameContent(current, next)) return false;
    }
    _current = next;
    return true;
  }

  void reset() => _current = null;

  static bool _sameContent(DownloadSnapshot a, DownloadSnapshot b) {
    return a.status == b.status &&
        a.received == b.received &&
        a.total == b.total &&
        a.sha1 == b.sha1 &&
        a.path == b.path &&
        a.message == b.message &&
        (a.speed - b.speed).abs() < 1;
  }
}

/// 后台下载端口：Android 由前台服务实现；其它平台不提供。
///
/// 之所以单独抽一层：页面既要「谁在跑」的实时快照，又要进程被杀后
/// 重新进入时把状态/断点捡回来，这些能力不该塞进 [AppUpdater]。
abstract interface class BackgroundUpdateDownloader {
  /// 当前平台/当前构建是否真的具备后台下载能力。
  Future<bool> supported();

  /// 状态事件流（原生前台服务推送，含通知栏操作引起的变化）。
  Stream<DownloadSnapshot> get snapshots;

  /// 冷启动恢复：读取持久化的下载状态（没有则 null）。
  Future<DownloadSnapshot?> restoreSnapshot(UpdatePackage package);

  /// 交给后台服务下载；语义与 [AppUpdater.download] 一致。
  Future<DownloadOutcome> startBackgroundDownload(
    UpdatePackage package, {
    required String target,
    int startSource = 0,
    void Function(DownloadProgress progress)? onProgress,
    required bool Function() isPaused,
  });

  Future<void> pauseBackgroundDownload();

  /// 取消并清掉断点/半成品，后续重新下载会从头开始。
  Future<void> cancelBackgroundDownload();
}

/// 原生后台下载没起来：调用方应回退到应用内下载，保证更新不被卡死。
class BackgroundDownloadUnavailable implements Exception {
  const BackgroundDownloadUnavailable();

  @override
  String toString() => '后台下载服务不可用。';
}
