import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/app/di/maintenance_providers.dart';
import 'package:wordbook/domain/update/update_manifest.dart';
import 'package:wordbook/domain/update/update_port.dart';
import 'package:wordbook/features/common/app_theme.dart';
import 'package:wordbook/features/settings/update_page.dart';
import 'package:wordbook/platform/update/update_notification_permission.dart';

const _sha1 = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

UpdateManifest _manifest() => const UpdateManifest(
  versionName: '0.14.2',
  versionCode: 1402,
  minSupportedCode: 0,
  url: 'https://example.com/app.apk',
  size: 1024 * 1024,
  sha1: _sha1,
  notes: '修复更新兜底入口',
);

UpdateCheck _check() => UpdateCheck(
  manifest: _manifest(),
  urgency: UpdateUrgency.optional,
  currentCode: 1401,
);

class _FakeUpdater implements AppUpdater {
  _FakeUpdater({
    this.checkError,
    this.downloadError,
    this.installResult = InstallResult.launched,
  });

  Object? checkError;
  Object? downloadError;
  InstallResult installResult;

  int openCount = 0;
  int downloadCalls = 0;
  int installCalls = 0;

  /// 非空时 download() 挂起，等测试手动完成（模拟切后台被挂起/中断）。
  Completer<DownloadOutcome>? gate;

  @override
  Future<UpdateCheck> check() async {
    if (checkError != null) throw checkError!;
    return _check();
  }

  @override
  Future<List<String>> deviceAbis() async => const ['arm64-v8a'];

  @override
  Future<DownloadOutcome> download(
    UpdatePackage package, {
    int startSource = 0,
    void Function(DownloadProgress progress)? onProgress,
    required bool Function() isPaused,
  }) async {
    downloadCalls++;
    if (downloadError != null) throw downloadError!;
    final pending = gate;
    if (pending != null) return pending.future;
    onProgress?.call(
      const DownloadProgress(
        received: 512 * 1024,
        total: 1024 * 1024,
        speed: 1024 * 1024,
        sourceIndex: 0,
        sourceCount: 2,
      ),
    );
    return const DownloadOutcome.completed('/tmp/wordbook-fake.apk');
  }

  @override
  Future<InstallResult> install(String apkPath) async {
    installCalls++;
    return installResult;
  }

  @override
  Future<void> openDownloadPage() async => openCount++;

  @override
  Future<bool> shouldPrompt(
    UpdateManifest manifest, {
    required bool forced,
  }) async => true;

  @override
  Future<void> rememberPrompt(UpdateManifest manifest) async {}

  @override
  Future<DateTime?> lastCheckAt() async => null;
}


Future<void> _pumpPage(WidgetTester tester, _FakeUpdater updater) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appUpdaterProvider.overrideWithValue(updater)],
      child: MaterialApp(theme: AppTheme.light(), home: const UpdatePage()),
    ),
  );
  await tester.pumpAndSettle();
}

Finder get _browserEntry => find.byKey(const ValueKey('open-download-page'));

/// 带后台下载能力的假 updater：状态由测试直接注入，验证页面怎么显示与联动。
class _BackgroundUpdater implements AppUpdater, BackgroundUpdateDownloader {
  _BackgroundUpdater({this.restored});

  DownloadSnapshot? restored;
  InstallResult installResult = InstallResult.launched;

  final StreamController<DownloadSnapshot> controller =
      StreamController<DownloadSnapshot>.broadcast();
  int downloadCalls = 0;
  int pauseCalls = 0;
  int cancelCalls = 0;
  int installCalls = 0;

  @override
  Future<bool> supported() async => true;

  @override
  Stream<DownloadSnapshot> get snapshots => controller.stream;

  @override
  Future<DownloadSnapshot?> restoreSnapshot(UpdatePackage package) async =>
      restored;

  @override
  Future<DownloadOutcome> startBackgroundDownload(
    UpdatePackage package, {
    required String target,
    int startSource = 0,
    void Function(DownloadProgress progress)? onProgress,
    required bool Function() isPaused,
  }) async {
    downloadCalls++;
    return const DownloadOutcome.completed('/tmp/wordbook-bg.apk');
  }

  @override
  Future<void> pauseBackgroundDownload() async => pauseCalls++;

  @override
  Future<void> cancelBackgroundDownload() async => cancelCalls++;

  @override
  Future<UpdateCheck> check() async => _check();

  @override
  Future<List<String>> deviceAbis() async => const ['arm64-v8a'];

  @override
  Future<DownloadOutcome> download(
    UpdatePackage package, {
    int startSource = 0,
    void Function(DownloadProgress progress)? onProgress,
    required bool Function() isPaused,
  }) async {
    downloadCalls++;
    return const DownloadOutcome.completed('/tmp/wordbook-bg.apk');
  }

  @override
  Future<InstallResult> install(String apkPath) async {
    installCalls++;
    return installResult;
  }

  @override
  Future<void> openDownloadPage() async {}

  @override
  Future<bool> shouldPrompt(
    UpdateManifest manifest, {
    required bool forced,
  }) async => true;

  @override
  Future<void> rememberPrompt(UpdateManifest manifest) async {}

  @override
  Future<DateTime?> lastCheckAt() async => null;
}

class _FakePermission implements UpdateNotificationPermission {
  _FakePermission({this.granted = true});

  bool granted;
  int requestCalls = 0;
  int settingsCalls = 0;

  @override
  Future<bool?> status() async => granted;

  @override
  Future<bool> request() async {
    requestCalls++;
    return granted;
  }

  @override
  Future<void> openSettings() async => settingsCalls++;
}

DownloadSnapshot _snapshot({
  required UpdateDownloadStatus status,
  int received = 0,
  String? message,
  String? kind,
  String? path,
}) {
  return DownloadSnapshot(
    status: status,
    received: received,
    total: 1024 * 1024,
    speed: 256 * 1024,
    sha1: _sha1,
    message: message,
    kind: kind,
    path: path,
    updatedAt: DateTime(2026, 12, 20, 10),
  );
}

Future<void> _pumpBackgroundPage(
  WidgetTester tester,
  _BackgroundUpdater updater, {
  UpdateNotificationPermission? permission,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appUpdaterProvider.overrideWithValue(updater),
        updateNotificationPermissionProvider.overrideWithValue(
          permission ?? _FakePermission(),
        ),
      ],
      child: MaterialApp(theme: AppTheme.light(), home: const UpdatePage()),
    ),
  );
  // 下载中/校验中有不定态进度条，不能 pumpAndSettle；多泵几帧等异步链路走完。
  for (var i = 0; i < 8; i++) {
    await tester.pump();
  }
}

void main() {
  testWidgets('有更新但未操作：浏览器兜底入口常驻，点击调用外部浏览器', (tester) async {
    final updater = _FakeUpdater();
    await _pumpPage(tester, updater);

    expect(find.text('发现新版本 0.14.2'), findsOneWidget);
    expect(_browserEntry, findsOneWidget);
    // 主路径按钮仍在，兜底不替换主按钮。
    expect(find.text('下载并安装'), findsOneWidget);

    await tester.tap(_browserEntry);
    await tester.pump();
    expect(updater.openCount, 1);
  });

  testWidgets('全部镜像下载失败：显示原因并保留兜底入口', (tester) async {
    final updater = _FakeUpdater(
      downloadError: const DownloadFailure('所有下载源都失败了，请稍后重试。'),
    );
    await _pumpPage(tester, updater);

    await tester.tap(find.text('下载并安装'));
    await tester.pumpAndSettle();

    expect(find.text('所有下载源都失败了，请稍后重试。'), findsOneWidget);
    expect(_browserEntry, findsOneWidget);

    await tester.tap(_browserEntry);
    await tester.pump();
    expect(updater.openCount, 1);
  });

  testWidgets('sha1 两次都不匹配：显示原因并保留兜底入口', (tester) async {
    final updater = _FakeUpdater(
      downloadError: const DownloadFailure(
        '安装包校验失败（sha1 不匹配），已删除，请稍后重试。',
        kind: DownloadFailureKind.checksum,
      ),
    );
    await _pumpPage(tester, updater);

    await tester.tap(find.text('下载并安装'));
    await tester.pumpAndSettle();

    expect(find.textContaining('sha1 不匹配'), findsOneWidget);
    expect(_browserEntry, findsOneWidget);
  });

  testWidgets('无「安装未知应用」权限：提示权限原因并保留兜底入口', (tester) async {
    final updater = _FakeUpdater(installResult: InstallResult.permissionDenied);
    await _pumpPage(tester, updater);

    await tester.tap(find.text('下载并安装'));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('install-failure')),
        matching: find.textContaining('安装未知应用'),
      ),
      findsOneWidget,
    );
    expect(_browserEntry, findsOneWidget);

    await tester.tap(_browserEntry);
    await tester.pump();
    expect(updater.openCount, 1);
  });

  testWidgets('系统安装器无法拉起：提示原因并保留兜底入口', (tester) async {
    final updater = _FakeUpdater(
      installResult: InstallResult.installerUnavailable,
    );
    await _pumpPage(tester, updater);

    await tester.tap(find.text('下载并安装'));
    await tester.pumpAndSettle();

    expect(find.textContaining('系统安装器没能拉起'), findsOneWidget);
    expect(_browserEntry, findsOneWidget);
  });

  testWidgets('清单请求失败：提示原因并保留兜底入口', (tester) async {
    final updater = _FakeUpdater(
      checkError: const UpdateFailure('检查更新失败，网络不可达。', isNetwork: true),
    );
    await _pumpPage(tester, updater);

    expect(find.text('检查更新失败，网络不可达。'), findsOneWidget);
    expect(find.textContaining('清单请求失败'), findsOneWidget);
    expect(_browserEntry, findsOneWidget);

    await tester.tap(_browserEntry);
    await tester.pump();
    expect(updater.openCount, 1);
  });

  testWidgets('启动更新弹窗：常驻浏览器入口且可打开', (tester) async {
    final updater = _FakeUpdater();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appUpdaterProvider.overrideWithValue(updater)],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => runStartupUpdateCheck(context, ref),
                  child: const Text('检查'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('检查'));
    await tester.pumpAndSettle();

    expect(find.text('发现新版本 0.14.2'), findsOneWidget);
    final dialogEntry = find.byKey(const ValueKey('dialog-open-download-page'));
    expect(dialogEntry, findsOneWidget);
    await tester.tap(dialogEntry);
    await tester.pump();
    expect(updater.openCount, 1);
  });

  group('后台下载状态（Android 前台服务）', () {
    testWidgets('下载中：显示状态、百分比与暂停/取消入口，暂停会通知原生', (tester) async {
      final updater = _BackgroundUpdater(
        restored: _snapshot(
          status: UpdateDownloadStatus.downloading,
          received: 512 * 1024,
        ),
      );
      await _pumpBackgroundPage(tester, updater);

      expect(find.text('下载中'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      expect(find.byKey(const ValueKey('pause-download')), findsOneWidget);
      expect(find.byKey(const ValueKey('cancel-download')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('pause-download')));
      await tester.pump();
      expect(updater.pauseCalls, 1);
      expect(find.text('正在暂停…'), findsOneWidget);
    });

    testWidgets('已暂停：显示已下载进度，可继续或取消', (tester) async {
      final updater = _BackgroundUpdater(
        restored: _snapshot(
          status: UpdateDownloadStatus.paused,
          received: 512 * 1024,
          message: '下载被系统中断，进度已保留，可以继续。',
        ),
      );
      await _pumpBackgroundPage(tester, updater);

      expect(find.text('已暂停'), findsOneWidget);
      expect(find.textContaining('512 KB / 1.0 MB'), findsOneWidget);
      expect(find.text('下载被系统中断，进度已保留，可以继续。'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('resume-download')));
      await tester.pump();
      await tester.pump();
      expect(updater.downloadCalls, 1);

      await tester.tap(find.byKey(const ValueKey('cancel-download')));
      await tester.pump();
      expect(updater.cancelCalls, greaterThanOrEqualTo(1));
      expect(find.text('下载并安装'), findsOneWidget);
    });

    testWidgets('校验中：显示「校验中」并允许取消', (tester) async {
      final updater = _BackgroundUpdater(
        restored: _snapshot(
          status: UpdateDownloadStatus.verifying,
          received: 1024 * 1024,
        ),
      );
      await _pumpBackgroundPage(tester, updater);

      expect(find.text('校验中'), findsOneWidget);
      expect(find.textContaining('sha1'), findsWidgets);
      expect(find.byKey(const ValueKey('cancel-download')), findsOneWidget);
    });

    testWidgets('待安装：直接给安装入口，点击拉起系统安装器', (tester) async {
      final updater = _BackgroundUpdater(
        restored: _snapshot(
          status: UpdateDownloadStatus.readyToInstall,
          received: 1024 * 1024,
          path: '/tmp/wordbook-bg.apk',
          message: '还没允许「安装未知应用」，系统安装器无法安装。',
        ),
      );
      await _pumpBackgroundPage(tester, updater);

      expect(find.text('待安装'), findsOneWidget);
      // 安装器被拦时的原因要带到页面上，并提供手动重试入口。
      expect(find.byKey(const ValueKey('install-hint')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('install-now')));
      await tester.pump();
      await tester.pump();
      expect(updater.installCalls, 1);
    });

    testWidgets('已失败：显示原因，可继续下载或换源', (tester) async {
      final updater = _BackgroundUpdater(
        restored: _snapshot(
          status: UpdateDownloadStatus.failed,
          received: 256 * 1024,
          message: '所有下载源都失败了，请稍后重试。',
        ),
      );
      await _pumpBackgroundPage(tester, updater);

      expect(find.text('已失败'), findsOneWidget);
      expect(find.text('所有下载源都失败了，请稍后重试。'), findsOneWidget);
      expect(find.text('继续下载'), findsOneWidget);
      expect(find.byKey(const ValueKey('cancel-download')), findsOneWidget);
    });

    testWidgets('通知权限被关：提示进度不可见，并把用户送到系统设置', (tester) async {
      final permission = _FakePermission(granted: false);
      final updater = _BackgroundUpdater();
      await _pumpBackgroundPage(
        tester,
        updater,
        permission: permission,
      );

      expect(find.byKey(const ValueKey('notification-hint')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('open-notification-settings')));
      await tester.pump();
      expect(permission.settingsCalls, 1);
    });

    testWidgets('原生推送「下载完成」：页面跟着切到待安装', (tester) async {
      final updater = _BackgroundUpdater();
      await _pumpBackgroundPage(tester, updater);
      expect(find.text('下载并安装'), findsOneWidget);

      updater.controller.add(
        _snapshot(
          status: UpdateDownloadStatus.readyToInstall,
          received: 1024 * 1024,
          path: '/tmp/wordbook-bg.apk',
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('待安装'), findsOneWidget);
      expect(find.byKey(const ValueKey('install-now')), findsOneWidget);
    });
  });

  group('应用内下载（iOS / 无后台能力）', () {
    testWidgets('切后台导致中断：回前台自动续传，不用用户再点一次', (tester) async {
      final updater = _FakeUpdater();
      final gate = Completer<DownloadOutcome>();
      updater.gate = gate;
      await _pumpPage(tester, updater);

      await tester.tap(find.text('下载并安装'));
      await tester.pump();
      expect(updater.downloadCalls, 1);
      expect(find.text('下载中'), findsOneWidget);

      // 切后台：Dart 下载被系统挂起，随后中断。
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      gate.completeError(const DownloadFailure('下载中断，进度已保留，可以重试。'));
      await tester.pump();
      await tester.pump();
      expect(find.text('已失败'), findsOneWidget);

      // 回前台：直接自动从断点续传，不需要用户点「继续下载」。
      updater.gate = null;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(updater.downloadCalls, 2);
    });

    testWidgets('暂停后保留进度：主按钮变成「继续下载」', (tester) async {
      final updater = _FakeUpdater();
      final gate = Completer<DownloadOutcome>();
      updater.gate = gate;
      await _pumpPage(tester, updater);

      await tester.tap(find.text('下载并安装'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('pause-download')));
      await tester.pump();
      expect(find.text('正在暂停…'), findsOneWidget);

      gate.complete(const DownloadOutcome.paused());
      await tester.pump();
      await tester.pump();

      expect(find.text('已暂停'), findsOneWidget);
      expect(find.text('继续下载'), findsOneWidget);
    });
  });
}
