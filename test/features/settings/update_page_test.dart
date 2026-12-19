import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/app/di/maintenance_providers.dart';
import 'package:wordbook/domain/update/update_manifest.dart';
import 'package:wordbook/domain/update/update_port.dart';
import 'package:wordbook/features/common/app_theme.dart';
import 'package:wordbook/features/settings/update_page.dart';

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
    if (downloadError != null) throw downloadError!;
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
  Future<InstallResult> install(String apkPath) async => installResult;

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
}
