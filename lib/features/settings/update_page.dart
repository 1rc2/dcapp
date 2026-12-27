import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/maintenance_providers.dart';
import '../../core/app_version.dart';
import '../../domain/update/update_manifest.dart';
import '../../domain/update/update_port.dart';
import '../common/status_views.dart';

/// P34 检查更新：清单 → 下载 → sha1 校验 → 系统安装器；失败降级浏览器。
///
/// 0.15.1：Android 的下载交给前台服务，页面只显示它报回来的真实状态
/// （下载中 / 已暂停 / 校验中 / 待安装 / 已失败），切后台、锁屏、
/// 通知栏操作、进程被杀重进都以这份状态为准；其它平台退回应用内下载，
/// 并在回到前台时自动接着下（Range 续传）。
class UpdatePage extends ConsumerStatefulWidget {
  const UpdatePage({super.key});

  @override
  ConsumerState<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends ConsumerState<UpdatePage>
    with WidgetsBindingObserver {
  bool _checking = true;
  UpdateCheck? _check;
  UpdatePackage? _package;
  String? _checkError;
  DownloadFailure? _downloadFailure;
  InstallResult? _installResult;

  /// 所有状态变化的唯一出口：原生事件、进度回调、冷启动恢复都进这里。
  final DownloadStateReducer _reducer = DownloadStateReducer();
  DownloadSnapshot? get _snapshot => _reducer.current;

  /// 是否有 download() 正在等待结果（不等于「正在传输字节」）。
  bool _downloading = false;
  bool _pauseRequested = false;
  bool _cancelRequested = false;
  bool _installing = false;
  int _lastSourceIndex = 0;

  StreamSubscription<DownloadSnapshot>? _eventSub;
  bool _backgroundAvailable = false;
  bool? _notificationGranted;

  /// 离开前台时正在下载：回前台若已经断了就自动续传（iOS 主路径）。
  bool _interruptedWhileBackground = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkUpdate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _eventSub?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _onForeground();
      return;
    }
    if (_downloading) {
      // 只有「切后台时还在下」才需要在回前台时检查/续传。
      _interruptedWhileBackground = true;
    }
  }

  BackgroundUpdateDownloader? get _inspector {
    final updater = ref.read(appUpdaterProvider);
    if (updater is BackgroundUpdateDownloader) {
      return updater as BackgroundUpdateDownloader;
    }
    return null;
  }

  Future<void> _checkUpdate() async {
    setState(() {
      _checking = true;
      _checkError = null;
      _downloadFailure = null;
      _installResult = null;
      _downloading = false;
      _pauseRequested = false;
      _cancelRequested = false;
    });
    _reducer.reset();
    try {
      final check = await ref.read(appUpdaterProvider).check();
      var package = check.manifest?.universal;
      if (check.manifest != null) {
        final abis = await ref.read(deviceAbisProvider.future);
        package = check.manifest!.packageForAbis(abis);
      }
      if (!mounted) return;
      setState(() {
        _check = check;
        _package = package;
        _checking = false;
        _lastSourceIndex = 0;
      });
      await _bindBackground();
      await _restoreState(package);
    } on UpdateFailure catch (error) {
      if (!mounted) return;
      setState(() {
        _checkError = error.message;
        _checking = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _checkError = '检查更新失败，请稍后再试。';
        _checking = false;
      });
    }
  }

  /// 订阅原生状态流：通知栏里暂停/继续/取消、后台下完，页面都能跟上。
  Future<void> _bindBackground() async {
    final inspector = _inspector;
    if (inspector == null) {
      _backgroundAvailable = false;
      return;
    }
    final supported = await inspector.supported();
    if (!mounted) return;
    _backgroundAvailable = supported;
    if (!supported) return;
    await _eventSub?.cancel();
    _eventSub = inspector.snapshots.listen(_onSnapshot);
    // 权限查询只是给提示用，不能挡住断点恢复。
    unawaited(_refreshNotificationPermission());
  }

  Future<void> _refreshNotificationPermission() async {
    final permission = ref.read(updateNotificationPermissionProvider);
    final granted = await permission.status();
    if (!mounted || granted == null) return;
    setState(() => _notificationGranted = granted);
  }

  /// 冷启动恢复：进程被杀前下到一半的进度、校验完成待安装的包。
  Future<void> _restoreState(UpdatePackage? package) async {
    final inspector = _inspector;
    if (package == null || inspector == null) return;
    final restored = await inspector.restoreSnapshot(package);
    if (!mounted || restored == null) return;
    if (restored.sha1.isNotEmpty && restored.sha1 != package.sha1) return;
    _applySnapshot(restored);
  }

  void _onSnapshot(DownloadSnapshot snapshot) {
    if (!mounted) return;
    final package = _package;
    if (package != null && snapshot.sha1.isNotEmpty && snapshot.sha1 != package.sha1) {
      return;
    }
    _applySnapshot(snapshot);
  }

  /// 状态进 reducer，顺带把失败原因与上次用的源同步给 UI。
  void _applySnapshot(DownloadSnapshot snapshot) {
    if (!_reducer.apply(snapshot)) return;
    setState(() {
      _lastSourceIndex = snapshot.sourceIndex;
      if (snapshot.status == UpdateDownloadStatus.failed) {
        _downloadFailure = DownloadFailure(
          snapshot.message ?? '下载失败，进度已保留，可以重试。',
          kind: switch (snapshot.kind) {
            'checksum' => DownloadFailureKind.checksum,
            'storage' => DownloadFailureKind.storage,
            _ => DownloadFailureKind.network,
          },
        );
      }
      if (snapshot.status == UpdateDownloadStatus.readyToInstall) {
        _downloadFailure = null;
      }
    });
  }

  void _onProgress(DownloadProgress progress) {
    if (!mounted) return;
    final package = _package;
    final snapshot = DownloadSnapshot(
      status: UpdateDownloadStatus.downloading,
      received: progress.received,
      total: progress.total,
      speed: progress.speed,
      sourceIndex: progress.sourceIndex,
      sourceCount: progress.sourceCount,
      sha1: package?.sha1 ?? '',
      updatedAt: DateTime.now(),
    );
    if (_reducer.apply(snapshot)) setState(() {});
  }

  Future<void> _onForeground() async {
    final package = _package;
    if (package != null) {
      await _restoreState(package);
    }
    if (!mounted || _downloading) {
      _interruptedWhileBackground = false;
      return;
    }
    // iOS/应用内下载：切后台会被系统挂起，回来自动用 Range 续上。
    // Android 前台服务正常情况下不需要（还没下完就不会走到这里）。
    final shouldResume = _interruptedWhileBackground &&
        !_backgroundAvailable &&
        (_snapshot == null ||
            _snapshot!.status == UpdateDownloadStatus.paused ||
            _snapshot!.status == UpdateDownloadStatus.failed);
    _interruptedWhileBackground = false;
    if (!shouldResume) return;
    await _downloadAndInstall();
  }

  Future<void> _ensureNotificationPermission() async {
    if (!_backgroundAvailable) return;
    final permission = ref.read(updateNotificationPermissionProvider);
    var granted = await permission.status();
    if (granted == null) return;
    if (!granted) granted = await permission.request();
    if (!mounted) return;
    setState(() => _notificationGranted = granted);
  }

  /// 应用内下载（iOS/旧路径）没有原生事件，最终状态在这一侧补一份，
  /// 保证页面照样能显示「已暂停 / 已失败 / 待安装」。
  void _applyLocalOutcome(
    UpdatePackage package, {
    required UpdateDownloadStatus status,
    String? path,
    String? message,
    DownloadFailureKind? kind,
  }) {
    final current = _snapshot;
    final snapshot = DownloadSnapshot(
      status: status,
      received: status == UpdateDownloadStatus.readyToInstall
          ? package.size
          : (current?.received ?? 0),
      total: package.size,
      sha1: package.sha1,
      path: path,
      message: message,
      kind: kind?.name,
      updatedAt: DateTime.now(),
    );
    if (_reducer.apply(snapshot)) setState(() {});
  }

  Future<void> _downloadAndInstall({int? startSource}) async {
    final package = _package;
    if (package == null || _downloading) return;
    if (startSource != null) _lastSourceIndex = startSource;
    await _ensureNotificationPermission();
    if (!mounted) return;
    setState(() {
      _downloading = true;
      _pauseRequested = false;
      _cancelRequested = false;
      _downloadFailure = null;
      _installResult = null;
    });
    try {
      final outcome = await ref
          .read(appUpdaterProvider)
          .download(
            package,
            startSource: _lastSourceIndex,
            onProgress: _onProgress,
            isPaused: () => _pauseRequested || _cancelRequested,
          );
      if (!mounted) return;
      if (_cancelRequested) {
        setState(() => _downloading = false);
        await _cancelDownload(notify: false);
        return;
      }
      setState(() => _downloading = false);
      if (outcome.cancelled) {
        await _cancelDownload(notify: false);
        return;
      }
      if (outcome.paused) {
        if (!_backgroundAvailable) {
          _applyLocalOutcome(package, status: UpdateDownloadStatus.paused);
        }
        setState(() => _pauseRequested = false);
        showToast(context, '已暂停，进度保留；点继续下载可以接着下。');
        return;
      }
      // 原生前台服务在 App 前台时会自己拉起安装器，这里只在
      // 「没有后台能力」（iOS/旧安装包/原生没起来）时按老路径安装。
      if (!_backgroundAvailable) {
        _applyLocalOutcome(
          package,
          status: UpdateDownloadStatus.readyToInstall,
          path: outcome.path,
        );
        setState(() => _installing = true);
        final result = await ref.read(appUpdaterProvider).install(outcome.path!);
        if (!mounted) return;
        setState(() {
          _installing = false;
          // 0.14.2：安装失败保留具体原因（无权限 / 拉起失败），
          // 浏览器兜底入口常驻在页面与弹窗上，不再用一次性对话框。
          _installResult = result.ok ? null : result;
        });
      }
    } on DownloadFailure catch (error) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _pauseRequested = false;
        _downloadFailure = error;
      });
      if (!_backgroundAvailable) {
        _applyLocalOutcome(
          package,
          status: UpdateDownloadStatus.failed,
          message: error.message,
          kind: error.kind,
        );
      }
    } on Object {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _pauseRequested = false;
        _downloadFailure = const DownloadFailure('下载中断，进度已保留，可以重试。');
      });
      if (!_backgroundAvailable) {
        _applyLocalOutcome(
          package,
          status: UpdateDownloadStatus.failed,
          message: '下载中断，进度已保留，可以重试。',
        );
      }
    }
  }

  Future<void> _pauseDownload() async {
    if (_pauseRequested) return;
    setState(() => _pauseRequested = true);
    if (_backgroundAvailable) {
      await _inspector?.pauseBackgroundDownload();
    }
  }

  /// 取消：删掉半成品与断点，状态回到「未开始」。
  Future<void> _cancelDownload({bool notify = true}) async {
    setState(() {
      _pauseRequested = true;
      _cancelRequested = true;
    });
    await _inspector?.cancelBackgroundDownload();
    if (!mounted) return;
    setState(() {
      _downloading = false;
      _pauseRequested = false;
      _cancelRequested = false;
      _downloadFailure = null;
      _installResult = null;
      _reducer.reset();
    });
    if (notify) showToast(context, '已取消下载，未完成的安装包已删除。');
  }

  /// 待安装状态下手动打开安装器（自动拉起被系统拦掉时的兜底）。
  Future<void> _installNow() async {
    final path = _snapshot?.path;
    if (path == null || _installing) return;
    setState(() {
      _installing = true;
      _installResult = null;
    });
    final result = await ref.read(appUpdaterProvider).install(path);
    if (!mounted) return;
    setState(() {
      _installing = false;
      _installResult = result.ok ? null : result;
    });
  }

  void _switchSource() {
    final count = _package?.sources.length ?? 1;
    if (count <= 1) {
      _downloadAndInstall(startSource: 0);
      return;
    }
    _downloadAndInstall(startSource: (_lastSourceIndex + 1) % count);
  }

  static String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  static String _formatSpeed(double bytesPerSecond) {
    if (bytesPerSecond <= 0) return '—';
    return '${_formatBytes(bytesPerSecond.round())}/s';
  }

  static String _formatRemaining(Duration? remaining) {
    if (remaining == null) return '正在估算…';
    if (remaining.inSeconds < 60) return '剩余约 ${remaining.inSeconds} 秒';
    return '剩余约 ${(remaining.inSeconds / 60).ceil()} 分钟';
  }

  String _progressLine(DownloadSnapshot snapshot) {
    final source = snapshot.sourceCount <= 1
        ? '直连'
        : '来源 ${snapshot.sourceIndex + 1}/${snapshot.sourceCount}';
    return '${_formatBytes(snapshot.received)} / ${_formatBytes(snapshot.total)}'
        ' · ${_formatSpeed(snapshot.speed)} · ${_formatRemaining(snapshot.remaining)} · $source';
  }

  Future<void> _openDownloadPage() async {
    await ref.read(appUpdaterProvider).openDownloadPage();
  }

  /// 0.14.2 常驻次级入口：失败态也不隐藏，放在主按钮下方。
  Widget _browserEntry() {
    return OutlinedButton.icon(
      key: const ValueKey('open-download-page'),
      onPressed: _openDownloadPage,
      icon: const Icon(Icons.open_in_browser, size: 18),
      label: const Text('用浏览器打开下载页'),
      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
    );
  }

  /// 通知权限被关：进度看不到，但仍能继续下载，给一条明确的恢复入口。
  Widget _notificationEntry() {
    if (_notificationGranted != false) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Icon(Icons.notifications_off_outlined, size: 16, color: scheme.error),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '通知权限没开，通知栏看不到下载进度（下载仍会继续）。',
              key: const ValueKey('notification-hint'),
              style: TextStyle(fontSize: 12, color: scheme.error),
            ),
          ),
          TextButton(
            key: const ValueKey('open-notification-settings'),
            onPressed: () =>
                ref.read(updateNotificationPermissionProvider).openSettings(),
            child: const Text('去开启'),
          ),
        ],
      ),
    );
  }

  /// 当前下载状态区块：状态词 + 进度条 + 细节 + 操作按钮。
  Widget _statusSection(UpdateCheck check) {
    final scheme = Theme.of(context).colorScheme;
    final snapshot = _snapshot;
    final busy = _downloading;
    // 刚点下载、还没收到第一条进度时也算「下载中」，别让按钮空转没反馈。
    final status = snapshot?.status ??
        (busy ? UpdateDownloadStatus.downloading : UpdateDownloadStatus.idle);
    final showProgress = status != UpdateDownloadStatus.idle;

    final List<Widget> buttons = [];
    switch (status) {
      case UpdateDownloadStatus.idle:
      case UpdateDownloadStatus.cancelled:
        buttons.add(
          FilledButton.icon(
            onPressed: busy ? null : () => _downloadAndInstall(),
            icon: Icon(snapshot == null ? Icons.download : Icons.play_arrow),
            label: Text(
              check.isForced == true ? '立即更新' : '下载并安装',
            ),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
        );
      case UpdateDownloadStatus.downloading:
      case UpdateDownloadStatus.verifying:
        buttons.add(
          OutlinedButton.icon(
            key: const ValueKey('pause-download'),
            onPressed: _pauseRequested || status == UpdateDownloadStatus.verifying
                ? null
                : _pauseDownload,
            icon: const Icon(Icons.pause),
            label: Text(_pauseRequested ? '正在暂停…' : '暂停'),
          ),
        );
        buttons.add(
          TextButton.icon(
            key: const ValueKey('cancel-download'),
            onPressed: _cancelDownload,
            icon: const Icon(Icons.close, size: 18),
            label: const Text('取消下载'),
          ),
        );
      case UpdateDownloadStatus.paused:
        buttons.add(
          FilledButton.icon(
            key: const ValueKey('resume-download'),
            onPressed: busy ? null : () => _downloadAndInstall(),
            icon: const Icon(Icons.play_arrow),
            label: const Text('继续下载'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
        );
        buttons.add(
          TextButton.icon(
            key: const ValueKey('cancel-download'),
            onPressed: _cancelDownload,
            icon: const Icon(Icons.close, size: 18),
            label: const Text('取消下载'),
          ),
        );
      case UpdateDownloadStatus.failed:
        buttons.add(
          FilledButton.icon(
            key: const ValueKey('resume-download'),
            onPressed: busy ? null : () => _downloadAndInstall(),
            icon: const Icon(Icons.refresh),
            label: const Text('继续下载'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
        );
        if ((_package?.sources.length ?? 1) > 1) {
          buttons.add(
            OutlinedButton.icon(
              onPressed: busy ? null : _switchSource,
              icon: const Icon(Icons.swap_horiz),
              label: const Text('换一个源继续'),
            ),
          );
        }
        buttons.add(
          TextButton.icon(
            key: const ValueKey('cancel-download'),
            onPressed: _cancelDownload,
            icon: const Icon(Icons.close, size: 18),
            label: const Text('取消下载'),
          ),
        );
      case UpdateDownloadStatus.readyToInstall:
        buttons.add(
          FilledButton.icon(
            key: const ValueKey('install-now'),
            onPressed: _installing ? null : _installNow,
            icon: const Icon(Icons.install_mobile),
            label: const Text('打开安装器'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
        );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showProgress) ...[
          Row(
            children: [
              Text(
                status.label,
                key: const ValueKey('download-status'),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              if (status == UpdateDownloadStatus.downloading &&
                  snapshot != null &&
                  snapshot.total > 0)
                Text(
                  '${(snapshot.fraction * 100).toStringAsFixed(0)}%',
                  style: TextStyle(fontSize: 12, color: scheme.primary),
                ),
              const Spacer(),
              if (_downloading && status.isActive)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: status == UpdateDownloadStatus.verifying ||
                    snapshot == null ||
                    snapshot.total <= 0
                ? null
                : snapshot.fraction,
          ),
          const SizedBox(height: 6),
          Text(
            snapshot == null
                ? '正在连接下载源…'
                : (status == UpdateDownloadStatus.verifying
                      ? '正在计算 sha1，校验通过后即可安装…'
                      : (status == UpdateDownloadStatus.readyToInstall
                            ? '安装包已下载并校验通过（${_formatBytes(snapshot.received)}）。'
                            : _progressLine(snapshot))),
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
          if (status == UpdateDownloadStatus.paused &&
              snapshot?.message != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                snapshot!.message!,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
          // 安装器被系统/权限拦住时，原生会带一句话回来，别让用户以为已经好了。
          if (status == UpdateDownloadStatus.readyToInstall &&
              snapshot?.message != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                snapshot!.message!,
                key: const ValueKey('install-hint'),
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
            ),
          const SizedBox(height: 10),
        ],
        ...buttons.map(
          (button) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SizedBox(width: double.infinity, child: button),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final check = _check;
    final manifest = check?.manifest;
    return Scaffold(
      appBar: AppBar(title: const Text('检查更新')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Row(
            children: [
              Icon(Icons.system_update_alt, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '当前版本 $appVersionLabel',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '版本比较只看 versionCode；官网渠道包不会推给应用商店渠道。',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          if (_checking) ...[
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Column(
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 10),
                    Text('正在检查更新…'),
                  ],
                ),
              ),
            ),
            _browserEntry(),
          ] else if (_checkError != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                NoticeBar(
                  message: _checkError!,
                  severity: NoticeSeverity.warning,
                ),
                const SizedBox(height: 8),
                FilledButton(onPressed: _checkUpdate, child: const Text('重试')),
                const SizedBox(height: 4),
                Text(
                  '清单请求失败时，可以先从浏览器下载安装包。',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                _browserEntry(),
              ],
            )
          else if (manifest == null) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '已是最新版本（$appVersionName）',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      '有新版本时这里会显示更新说明和下载按钮。',
                      style: TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _checkUpdate, child: const Text('再检查一次')),
            const SizedBox(height: 8),
            _browserEntry(),
          ] else ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '发现新版本 ${manifest.versionName}',
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (check != null && check.isForced)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.errorContainer,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '必须更新',
                              style: TextStyle(
                                fontSize: 10,
                                color: scheme.onErrorContainer,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${_package?.label ?? '通用包'} · ${_package?.sizeLabel ?? manifest.sizeLabel}'
                      ' · build ${manifest.versionCode}'
                      '${manifest.minOs == null ? '' : ' · ${manifest.minOs}'}',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    if (manifest.notesPreview.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        manifest.notesPreview,
                        style: const TextStyle(fontSize: 13, height: 1.6),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (_downloadFailure != null) ...[
              const SizedBox(height: 8),
              NoticeBar(
                message: _downloadFailure!.message,
                severity: NoticeSeverity.error,
              ),
            ],
            if (_installResult != null && !_installResult!.ok) ...[
              const SizedBox(height: 8),
              NoticeBar(
                key: const ValueKey('install-failure'),
                message: '${_installResult!.reason}。可改用浏览器下载安装包。',
                severity: NoticeSeverity.error,
              ),
            ],
            const SizedBox(height: 16),
            _statusSection(check!),
            _notificationEntry(),
            const SizedBox(height: 8),
            _browserEntry(),
            const SizedBox(height: 8),
            Text(
              '下载完成后会校验 sha1；校验不通过会删除文件并要求重试。'
              'Android 下载走系统的前台服务：切到后台、锁屏都会继续下，'
              '通知栏能看进度并暂停/继续，权限只用于这件事。'
              '部分机型（多为国产 ROM）需要在系统设置里允许「后台运行」才不会被清理，'
              '本应用不申请电池优化白名单。'
              '应用内更新失败时，可用上面的浏览器入口兜底。',
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 24),
          const Text(
            'iOS 只能通过 App Store 更新；应用内下载安装仅在 Android 提供。',
            style: TextStyle(fontSize: 11),
          ),
        ],
      ),
    );
  }
}
/// 启动时静默检查：失败不打扰；有更新且未在 24h 内提示过才弹窗。
Future<void> runStartupUpdateCheck(BuildContext context, WidgetRef ref) async {
  try {
    final updater = ref.read(appUpdaterProvider);
    final check = await updater.check();
    final manifest = check.manifest;
    if (manifest == null || !check.hasUpdate) return;
    if (!await updater.shouldPrompt(manifest, forced: check.isForced)) return;
    await updater.rememberPrompt(manifest);
    if (!context.mounted) return;
    if (check.isForced) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => PopScope(
          canPop: false,
          child: AlertDialog(
            title: Text('需要更新到 ${manifest.versionName}'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '当前版本 ${check.currentCode} 已不再支持，需要更新后才能继续使用。\n\n'
                  '${manifest.notesPreview}',
                ),
                const SizedBox(height: 4),
                // 0.14.2：弹窗也常驻浏览器兜底，不依赖应用内下载器。
                TextButton.icon(
                  key: const ValueKey('dialog-open-download-page'),
                  onPressed: () =>
                      ref.read(appUpdaterProvider).openDownloadPage(),
                  icon: const Icon(Icons.open_in_browser, size: 18),
                  label: const Text('用浏览器打开下载页'),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('立即更新'),
              ),
              TextButton(
                onPressed: () => SystemNavigator.pop(),
                child: const Text('退出应用'),
              ),
            ],
          ),
        ),
      );
      if (context.mounted) {
        Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const UpdatePage()));
      }
      return;
    }
    final go = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('发现新版本 ${manifest.versionName}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${manifest.sizeLabel}\n\n${manifest.notesPreview}'),
            const SizedBox(height: 4),
            // 0.14.2：弹窗也常驻浏览器兜底，不依赖应用内下载器。
            TextButton.icon(
              key: const ValueKey('dialog-open-download-page'),
              onPressed: () => ref.read(appUpdaterProvider).openDownloadPage(),
              icon: const Icon(Icons.open_in_browser, size: 18),
              label: const Text('用浏览器打开下载页'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('稍后'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('去更新'),
          ),
        ],
      ),
    );
    if (go == true && context.mounted) {
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const UpdatePage()));
    }
  } on Object {
    // 自动检查静默失败，不打扰用户。
  }
}
