import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/maintenance_providers.dart';
import '../../core/app_version.dart';
import '../../domain/update/update_manifest.dart';
import '../../domain/update/update_port.dart';
import '../common/status_views.dart';

/// P34 检查更新：清单 → 下载 → sha1 校验 → 系统安装器；失败降级浏览器。
class UpdatePage extends ConsumerStatefulWidget {
  const UpdatePage({super.key});

  @override
  ConsumerState<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends ConsumerState<UpdatePage> {
  bool _checking = true;
  bool _downloading = false;
  bool _pauseRequested = false;
  UpdateCheck? _check;
  UpdatePackage? _package;
  String? _checkError;
  DownloadFailure? _downloadFailure;
  InstallResult? _installResult;
  DownloadProgress? _progress;
  int _lastSourceIndex = 0;

  @override
  void initState() {
    super.initState();
    _checkUpdate();
  }

  Future<void> _checkUpdate() async {
    setState(() {
      _checking = true;
      _checkError = null;
      _downloadFailure = null;
      _installResult = null;
    });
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
        _progress = null;
        _downloadFailure = null;
        _lastSourceIndex = 0;
      });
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

  Future<void> _downloadAndInstall({int? startSource}) async {
    final package = _package;
    if (package == null || _downloading) return;
    if (startSource != null) _lastSourceIndex = startSource;
    setState(() {
      _downloading = true;
      _pauseRequested = false;
      _downloadFailure = null;
      _installResult = null;
    });
    try {
      final outcome = await ref
          .read(appUpdaterProvider)
          .download(
            package,
            startSource: _lastSourceIndex,
            onProgress: (progress) {
              if (!mounted) return;
              setState(() => _progress = progress);
            },
            isPaused: () => _pauseRequested,
          );
      if (!mounted) return;
      if (outcome.paused) {
        setState(() {
          _downloading = false;
          _pauseRequested = false;
        });
        showToast(context, '已暂停，进度保留；点继续下载可以接着下。');
        return;
      }
      setState(() => _downloading = false);
      final result = await ref.read(appUpdaterProvider).install(outcome.path!);
      if (!mounted) return;
      // 0.14.2：安装失败保留具体原因（无权限 / 拉起失败），
      // 浏览器兜底入口常驻在页面与弹窗上，不再用一次性对话框。
      if (!result.ok) {
        setState(() => _installResult = result);
      }
    } on DownloadFailure catch (error) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _pauseRequested = false;
        _downloadFailure = error;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _pauseRequested = false;
        _downloadFailure = const DownloadFailure('下载中断，进度已保留，可以重试。');
      });
    }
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

  String _progressLine(DownloadProgress progress) {
    final source = progress.sourceCount <= 1
        ? '直连'
        : '来源 ${progress.sourceIndex + 1}/${progress.sourceCount}';
    return '${_formatBytes(progress.received)} / ${_formatBytes(progress.total)}'
        ' · ${_formatSpeed(progress.speed)} · ${_formatRemaining(progress.remaining)} · $source';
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
            if (_downloading) ...[
              LinearProgressIndicator(value: _progress?.fraction),
              const SizedBox(height: 6),
              Text(
                _progress == null ? '正在连接下载源…' : _progressLine(_progress!),
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _pauseRequested
                    ? null
                    : () => setState(() => _pauseRequested = true),
                icon: const Icon(Icons.pause),
                label: Text(_pauseRequested ? '正在暂停…' : '暂停'),
              ),
            ] else ...[
              if (_progress != null && _progress!.received > 0) ...[
                LinearProgressIndicator(value: _progress!.fraction),
                const SizedBox(height: 6),
                Text(
                  '已保留进度：${_progressLine(_progress!)}',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              FilledButton.icon(
                onPressed: () => _downloadAndInstall(),
                icon: Icon(
                  _progress == null ? Icons.download : Icons.play_arrow,
                ),
                label: Text(
                  _progress == null
                      ? (check?.isForced == true ? '立即更新' : '下载并安装')
                      : '继续下载',
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
              ),
              if (_downloadFailure != null) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _switchSource,
                  icon: const Icon(Icons.swap_horiz),
                  label: const Text('换一个源继续'),
                ),
              ],
            ],
            const SizedBox(height: 8),
            _browserEntry(),
            const SizedBox(height: 8),
            Text(
              '下载完成后会校验 sha1；校验不通过会删除文件并要求重试。'
              'Android 首次安装需要允许「安装未知应用」。'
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
