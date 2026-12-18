import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/update/update_manifest.dart';

void main() {
  Map<String, Object?> validJson({Map<String, Object?> overrides = const {}}) =>
      {
        'schema': 1,
        'versionName': '0.3.0',
        'versionCode': 300,
        'minSupportedCode': 200,
        'url': 'https://example.com/app-0.3.0.apk',
        'size': 62796010,
        'sha1': 'd0228bfbc90fcd4e36f47256b0a5f4a75bdbd5d5',
        'notes': '1. 新增 AI 配置\n2. 新增每日提醒',
        'channel': 'official',
        ...overrides,
      };

  test('合法清单解析成功', () {
    final manifest = UpdateManifest.tryParse(validJson());
    expect(manifest, isNotNull);
    expect(manifest!.versionCode, 300);
    expect(manifest.sha1, hasLength(40));
    expect(manifest.sizeLabel, '59.9 MB');
  });

  test('schema 不认识 / 必填缺失 / 非 https 地址 / sha1 非法 → 当作没有更新', () {
    expect(
      UpdateManifest.tryParse(validJson(overrides: {'schema': 2})),
      isNull,
    );
    expect(
      UpdateManifest.tryParse(validJson(overrides: {'versionCode': null})),
      isNull,
    );
    expect(
      UpdateManifest.tryParse(
        validJson(overrides: {'url': 'ftp://a.com/a.apk'}),
      ),
      isNull,
    );
    expect(UpdateManifest.tryParse(validJson(overrides: {'size': 0})), isNull);
    expect(
      UpdateManifest.tryParse(validJson(overrides: {'sha1': 'abc'})),
      isNull,
    );
    expect(UpdateManifest.tryParse(null), isNull);
    expect(UpdateManifest.tryParse('oops'), isNull);
  });

  test('versionCode 比较：更新 / 相同 / 回退', () {
    final manifest = UpdateManifest.tryParse(validJson())!;
    expect(
      evaluateUpdate(
        manifest,
        currentCode: 200,
        currentChannel: 'official',
      ).urgency,
      UpdateUrgency.optional,
    );
    expect(
      evaluateUpdate(
        manifest,
        currentCode: 300,
        currentChannel: 'official',
      ).hasUpdate,
      isFalse,
    );
    expect(
      evaluateUpdate(
        manifest,
        currentCode: 400,
        currentChannel: 'official',
      ).hasUpdate,
      isFalse,
    );
  });

  test('强制更新：force 或低于 minSupportedCode', () {
    final forced = UpdateManifest.tryParse(
      validJson(overrides: {'force': true}),
    )!;
    expect(
      evaluateUpdate(
        forced,
        currentCode: 200,
        currentChannel: 'official',
      ).isForced,
      isTrue,
    );
    final minHigh = UpdateManifest.tryParse(
      validJson(overrides: {'minSupportedCode': 250}),
    )!;
    expect(
      evaluateUpdate(
        minHigh,
        currentCode: 200,
        currentChannel: 'official',
      ).isForced,
      isTrue,
    );
    expect(
      evaluateUpdate(
        minHigh,
        currentCode: 260,
        currentChannel: 'official',
      ).isForced,
      isFalse,
    );
  });

  test('渠道不一致视为无更新，避免官网包推给商店包', () {
    final manifest = UpdateManifest.tryParse(validJson())!;
    expect(
      evaluateUpdate(
        manifest,
        currentCode: 200,
        currentChannel: 'play',
      ).hasUpdate,
      isFalse,
    );
  });

  test('更新说明只预览前 6 行', () {
    final manifest = UpdateManifest.tryParse(
      validJson(overrides: {'notes': '1\n2\n3\n4\n5\n6\n7\n8'}),
    )!;
    expect(manifest.notesPreview, '1\n2\n3\n4\n5\n6');
  });

  test('提示频率：同一版本 24h 内只弹一次，强制更新不受限制', () {
    final manifest = UpdateManifest.tryParse(validJson())!;
    final check = evaluateUpdate(
      manifest,
      currentCode: 200,
      currentChannel: 'official',
    );
    final now = DateTime(2026, 12, 17, 20);
    expect(
      shouldPromptUpdate(
        check: check,
        lastPromptCode: 300,
        lastPromptAt: now.subtract(const Duration(hours: 1)),
        now: now,
      ),
      isFalse,
    );
    expect(
      shouldPromptUpdate(
        check: check,
        lastPromptCode: 300,
        lastPromptAt: now.subtract(const Duration(hours: 25)),
        now: now,
      ),
      isTrue,
    );
    expect(
      shouldPromptUpdate(
        check: check,
        lastPromptCode: null,
        lastPromptAt: null,
        now: now,
      ),
      isTrue,
    );

    final forcedManifest = UpdateManifest.tryParse(
      validJson(overrides: {'force': true}),
    )!;
    final forced = evaluateUpdate(
      forcedManifest,
      currentCode: 200,
      currentChannel: 'official',
    );
    expect(
      shouldPromptUpdate(
        check: forced,
        lastPromptCode: 300,
        lastPromptAt: now.subtract(const Duration(minutes: 5)),
        now: now,
      ),
      isTrue,
    );
  });

  test('variants：按设备首选 ABI 选包，无匹配回退通用包', () {
    final sha = List.filled(40, 'b').join();
    final manifest = UpdateManifest.tryParse({
      ...validJson(),
      'mirrors': ['https://ghproxy.net/https://example.com/app.apk'],
      'variants': [
        {
          'abi': 'arm64-v8a',
          'url': 'https://example.com/app-arm64.apk',
          'size': 24000000,
          'sha1': sha,
          'mirrors': ['https://ghproxy.net/https://example.com/app-arm64.apk'],
        },
        {
          'abi': 'armeabi-v7a',
          'url': 'https://example.com/app-v7a.apk',
          'size': 23000000,
          'sha1': sha,
        },
        {
          'abi': 'x86_64',
          'url': 'https://example.com/app-x86_64.apk',
          'size': 25000000,
          'sha1': sha,
        },
      ],
    })!;

    expect(manifest.variants, hasLength(3));
    final arm64 = manifest.packageForAbis(['arm64-v8a', 'armeabi-v7a']);
    expect(arm64.abi, 'arm64-v8a');
    expect(arm64.sources, hasLength(2));
    expect(arm64.label, 'arm64-v8a');

    final v7a = manifest.packageForAbis(['armeabi-v7a']);
    expect(v7a.abi, 'armeabi-v7a');
    expect(v7a.sources, hasLength(1));

    final universal = manifest.packageForAbis(['mips64']);
    expect(universal.isUniversal, isTrue);
    expect(universal.sha1, manifest.sha1);
    expect(universal.sources, hasLength(2));
    expect(universal.sizeLabel, '59.9 MB');
  });

  test('变体字段非法只跳过该条，不影响通用包', () {
    final manifest = UpdateManifest.tryParse({
      ...validJson(),
      'variants': [
        {'abi': 'arm64-v8a', 'url': 'ftp://bad', 'size': 1, 'sha1': 'x'},
        {
          'abi': 'arm64-v8a',
          'url': 'https://example.com/ok.apk',
          'size': 100,
          'sha1': List.filled(40, 'c').join(),
        },
      ],
    })!;
    expect(manifest.variants, hasLength(1));
    expect(manifest.packageForAbis(['arm64-v8a']).size, 100);
  });
}
